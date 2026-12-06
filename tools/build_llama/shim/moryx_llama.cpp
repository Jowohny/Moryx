// The decode loops are ported from llama.cpp's examples/speculative-simple (tag b13024).
#include "moryx_llama.h"

#include "common.h"
#include "llama.h"
#include "sampling.h"
#include "speculative.h"

#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace {
constexpr int kDraftMax = 10;     // clamped by the loader to the DSpark sidecar's block size (9)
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
    common_speculative_init_result_ptr init_dft;
    llama_model *model = nullptr;
    llama_context *ctx = nullptr;
    llama_context *ctx_dft = nullptr;
    common_speculative *spec = nullptr;
};

extern "C" mx_engine *mx_load(const char *target_path, const char *draft_path, int n_ctx,
                              mx_progress_cb progress, void *user, char *err, int err_len) {
    static bool backend_ready = false;
    if (!backend_ready) {
        llama_backend_init();
        backend_ready = true;
    }

    auto *e = new mx_engine();
    common_params &p = e->params;
    p.model.path = target_path;
    p.n_ctx = n_ctx;
    p.n_gpu_layers = kGpuLayersAll;
    p.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;
    p.load_mode = LLAMA_LOAD_MODE_MMAP; // map the GGUF from disk, never copy it into RAM
    p.warmup = false;
    p.sampling.temp = 0.0f; // greedy
    p.sampling.top_k = 1;
    p.load_progress_callback = progress;
    p.load_progress_callback_user_data = user;

    const bool with_draft = draft_path && *draft_path;
    if (with_draft) {
        p.speculative.types = {COMMON_SPECULATIVE_TYPE_DRAFT_DSPARK};
        p.speculative.draft.mparams.path = draft_path;
        p.speculative.draft.n_max = kDraftMax;
        p.speculative.draft.n_min = 0;
        p.speculative.draft.n_gpu_layers = kGpuLayersAll;
        const auto limits = common_speculative_get_output_limits(p.n_batch, p.n_parallel,
                                                                 common_speculative_n_max(&p.speculative));
        p.n_outputs_max = limits.total;
        p.n_outputs_max_per_seq = limits.per_seq;
    }

    // The CLI parser normally turns the default thread counts (-1) into real ones; we skip the parser.
    postprocess_cpu_params(p.cpuparams, nullptr);
    postprocess_cpu_params(p.cpuparams_batch, &p.cpuparams);
    postprocess_cpu_params(p.speculative.draft.cpuparams, &p.cpuparams);
    postprocess_cpu_params(p.speculative.draft.cpuparams_batch, &p.cpuparams_batch);

    try {
        e->init_tgt = common_init_from_params(p);
        e->model = e->init_tgt->model();
        e->ctx = e->init_tgt->context();
        if (!e->model || !e->ctx) throw std::runtime_error("failed to load the model");

        if (with_draft) {
            common_params p_dft = common_base_params_to_speculative(p);
            p_dft.load_progress_callback = nullptr; // the drafter is small; progress is the target's
            e->init_dft = common_speculative_init_from_params(p_dft, e->model, e->ctx);
            p.speculative.draft.ctx_tgt = e->ctx;
            p.speculative.draft.ctx_dft = e->init_dft->context();
            e->ctx_dft = p.speculative.draft.ctx_dft;
            e->spec = common_speculative_init(p.speculative, 1);
            if (!e->spec) throw std::runtime_error("failed to initialize DSpark");
        }
    } catch (const std::exception &ex) {
        set_err(err, err_len, ex.what());
        mx_free(e);
        return nullptr;
    }
    return e;
}

extern "C" bool mx_has_draft(const mx_engine *e) { return e && e->spec; }

extern "C" void mx_free(mx_engine *e) {
    if (!e) return;
    if (e->spec) common_speculative_free(e->spec);
    e->init_dft.reset();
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

extern "C" int mx_generate(mx_engine *e, const char *system, const char *user_msg, int max_tokens, bool use_draft,
                           mx_token_cb on_token, void *user, mx_stats *out) {
    if (!e) return -1;
    mx_stats stats{};
    const double t0 = now_ms();
    llama_context *ctx = e->ctx;
    const llama_vocab *vocab = llama_model_get_vocab(e->model);
    const llama_seq_id seq = 0;

    llama_memory_clear(llama_get_memory(ctx), true);
    if (e->ctx_dft) llama_memory_clear(llama_get_memory(e->ctx_dft), true);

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

    const bool draft = use_draft && e->spec;
    if (!draft) {
        // Plain greedy decoding.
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
    } else {
        // DSpark: draft -> verify on the target -> accept (examples/speculative-simple).
        common_speculative *spec = e->spec;
        llama_context *ctx_dft = e->ctx_dft;
        const bool ckpt_tgt = common_context_can_seq_rm(ctx) == COMMON_CONTEXT_SEQ_RM_TYPE_FULL;
        const bool ckpt_dft = ctx_dft && common_context_can_seq_rm(ctx_dft) == COMMON_CONTEXT_SEQ_RM_TYPE_FULL;

        {
            common_batch batch_prompt(ctx);
            for (size_t i = 0; i + 1 < inp.size(); ++i) batch_prompt.add(inp[i], (llama_pos) i, seq, false);
            if (llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch_prompt.get()) != 0) return -3;
            if (!common_speculative_process(spec, batch_prompt)) return -4;
        }
        llama_token id_last = inp.back();
        llama_tokens prompt_tgt(inp.begin(), inp.end() - 1);
        prompt_tgt.reserve(llama_n_ctx(ctx));
        int n_past = (int) inp.size() - 1;
        common_speculative_begin(spec, seq, prompt_tgt);

        common_batch batch_tgt(ctx);
        llama_tokens draft_toks;
        common_prompt_checkpoint ckpt;

        while (!stop) {
            if (draft_toks.empty()) {
                ckpt.update_pos(prompt_tgt.size(), llama_memory_seq_pos_min(llama_get_memory(ctx), seq),
                                llama_memory_seq_pos_max(llama_get_memory(ctx), seq));
                if (ckpt_dft) ckpt.update_dft(ctx_dft, seq, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY);

                int n_draft_max = (int) llama_n_ctx(ctx) - n_past - 2;
                n_draft_max = std::max(std::min(n_draft_max, max_tokens - stats.n_gen - 1), 0);
                common_speculative_get_draft_params(spec, seq) = {true, n_draft_max, n_past, id_last, &prompt_tgt,
                                                                  &draft_toks};
                common_speculative_draft(spec);

                if (!draft_toks.empty() && ckpt_tgt) ckpt.update_tgt(ctx, seq, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY);
                if (ctx_dft) {
                    if (ckpt_dft && !ckpt.load_dft(ctx_dft, seq, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY)) return -5;
                    llama_memory_seq_rm(llama_get_memory(ctx_dft), seq, ckpt.pos_max + 1, -1);
                }
            }

            batch_tgt.clear();
            batch_tgt.add(id_last, n_past++, seq, true);
            for (size_t i = 0; i < draft_toks.size(); ++i)
                batch_tgt.add(draft_toks[i], n_past + (llama_pos) i, seq, true);
            if (llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch_tgt.get()) != 0) return -3;
            if (!common_speculative_process(spec, batch_tgt)) return -4;

            common_sampler_ptr smpl_save;
            if (ckpt_tgt) smpl_save.reset(common_sampler_clone(smpl.get()));
            const size_t n_draft = draft_toks.size();
            auto ids = common_sampler_sample_and_accept_n(smpl.get(), ctx, draft_toks);

            if (ckpt_tgt && ids.size() - 1 < n_draft) {
                // Partial acceptance on a context without partial removal: restore and replay the accepted part.
                draft_toks = std::move(ids);
                if (!ckpt.load_tgt(ctx, seq, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY)) return -5;
                llama_memory_seq_rm(llama_get_memory(ctx), seq, ckpt.pos_max + 1, -1);
                if (ctx_dft) {
                    if (!ckpt.load_dft(ctx_dft, seq, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY)) return -5;
                    llama_memory_seq_rm(llama_get_memory(ctx_dft), seq, ckpt.pos_max + 1, -1);
                }
                prompt_tgt.resize(ckpt.n_tokens);
                smpl = std::move(smpl_save);
                n_past = (int) prompt_tgt.size();
                continue;
            }

            common_speculative_accept(spec, seq, (uint16_t) (ids.size() - 1));
            n_past += (int) ids.size() - 1;
            stats.draft_n += (int) n_draft;
            stats.draft_accepted += (int) ids.size() - 1;

            for (size_t i = 0; i < ids.size() && !stop; ++i) {
                prompt_tgt.push_back(id_last);
                id_last = ids[i];
                if (llama_vocab_is_eog(vocab, id_last)) { stop = true; break; }
                emit(id_last);
            }
            draft_toks.clear();
            llama_memory_seq_rm(llama_get_memory(ctx), seq, n_past, -1);
            if (ctx_dft) llama_memory_seq_rm(llama_get_memory(ctx_dft), seq, n_past, -1);
        }
    }

    stats.total_ms = now_ms() - t0;
    if (out) *out = stats;
    return 0;
}
