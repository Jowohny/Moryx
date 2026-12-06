// Greedy decoding on llama.cpp (tag b13024), built on its common/ helpers.
#include "moryx_llama.h"

#include "common.h"
#include "llama.h"
#include "sampling.h"

#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {
constexpr int kGpuLayersAll = 99;

double now_ms() {
    using namespace std::chrono;
    return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

void set_err(char *err, int len, const std::string &msg) {
    if (err && len > 0) snprintf(err, (size_t) len, "%s", msg.c_str());
}
} // namespace

struct mx_engine {
    common_params params;
    common_init_result_ptr init_tgt;
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
};

extern "C" mx_engine *mx_load(const char *model_path, int n_ctx,
                              mx_progress_cb progress, void *user, char *err, int err_len) {
    static bool backend_ready = false;
    if (!backend_ready) {
        llama_backend_init();
        backend_ready = true;
    }

    auto *e = new mx_engine();
    common_params &p = e->params;
    p.model.path = model_path;
    p.n_ctx = n_ctx;
    p.n_gpu_layers = kGpuLayersAll;
    p.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
    p.load_mode = LLAMA_LOAD_MODE_MMAP; // map the GGUF from disk, never copy it into RAM
    p.warmup = false;
    p.sampling.temp = 0.0f; // greedy
    p.sampling.top_k = 1;
    p.load_progress_callback = progress;
    p.load_progress_callback_user_data = user;

    // The CLI parser normally turns the default thread counts (-1) into real ones; we skip the parser.
    postprocess_cpu_params(p.cpuparams, nullptr);
    postprocess_cpu_params(p.cpuparams_batch, &p.cpuparams);

    try {
        e->init_tgt = common_init_from_params(p);
        e->model = e->init_tgt->model();
        e->ctx = e->init_tgt->context();
        if (!e->model || !e->ctx) throw std::runtime_error("failed to load the model");
    } catch (const std::exception &ex) {
        set_err(err, err_len, ex.what());
        mx_free(e);
        return nullptr;
    }
    return e;
}

extern "C" void mx_free(mx_engine *e) {
    if (!e) return;
    e->init_tgt.reset();
    delete e;
}

static std::string chat_prompt(llama_model *model, const char *system, const char *user_msg) {
    std::vector<llama_chat_message> msgs;
    if (system && *system) msgs.push_back({"system", system});
    msgs.push_back({"user", user_msg});
    const char *tmpl = llama_model_chat_template(model, nullptr);
    std::vector<char> buf(4096);
    int n = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), true, buf.data(), (int32_t) buf.size());
    if (n > (int) buf.size()) {
        buf.resize((size_t) n);
        n = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), true, buf.data(), (int32_t) buf.size());
    }
    return n < 0 ? std::string(user_msg) : std::string(buf.data(), (size_t) n);
}

extern "C" int mx_generate(mx_engine *e, const char *system, const char *user_msg, int max_tokens,
                           mx_token_cb on_token, void *user, mx_stats *out) {
    if (!e) return -1;
    mx_stats stats{};
    const double t0 = now_ms();
    llama_context *ctx = e->ctx;
    const llama_vocab *vocab = llama_model_get_vocab(e->model);
    const llama_seq_id seq = 0;

    llama_memory_clear(llama_get_memory(ctx), true);

    // The chat template already writes the start-of-text token.
    std::vector<llama_token> inp = common_tokenize(ctx, chat_prompt(e->model, system, user_msg), false, true);
    stats.n_prompt = (int) inp.size();
    if (inp.empty() || (int) inp.size() >= (int) llama_n_ctx(ctx) - 4) return -2;

    common_sampler_ptr smpl(common_sampler_init(e->model, e->params.sampling));
    bool stop = false;
    auto emit = [&](llama_token id) {
        if (stats.n_gen == 0) stats.ttft_ms = now_ms() - t0;
        stats.n_gen++;
        const std::string piece = common_token_to_piece(ctx, id);
        if (!on_token(piece.c_str(), user)) stop = true;
        if (stats.n_gen >= max_tokens) stop = true;
    };

    common_batch batch(ctx);
    for (size_t i = 0; i < inp.size(); ++i) batch.add(inp[i], (llama_pos) i, seq, i + 1 == inp.size());
    if (llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch.get()) != 0) return -3;
    llama_pos n_past = (llama_pos) inp.size();
    while (!stop) {
        const llama_token id = common_sampler_sample(smpl.get(), ctx, -1);
        common_sampler_accept(smpl.get(), id, true);
        if (llama_vocab_is_eog(vocab, id)) break;
        emit(id);
        if (stop) break;
        batch.clear();
        batch.add(id, n_past++, seq, true);
        if (llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch.get()) != 0) return -3;
    }

    stats.total_ms = now_ms() - t0;
    if (out) *out = stats;
    return 0;
}
