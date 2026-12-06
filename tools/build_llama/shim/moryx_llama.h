// Moryx's C wrapper around llama.cpp: load System 2 (+ optional DSpark drafter) and stream a greedy reply.
// One engine must be used from one thread at a time.
#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct mx_engine mx_engine;

typedef struct {
    int n_prompt, n_gen, draft_n, draft_accepted;
    double ttft_ms, total_ms;
} mx_stats;

typedef bool (*mx_progress_cb)(float progress, void *user); // return false to abort the load
typedef bool (*mx_token_cb)(const char *piece, void *user); // return false to stop generating

mx_engine *mx_load(const char *target_path, const char *draft_path /* NULL = no drafter */,
                   int n_ctx, mx_progress_cb progress, void *user, char *err, int err_len);
int  mx_generate(mx_engine *e, const char *system, const char *user_msg, int max_tokens,
                 bool use_draft, mx_token_cb on_token, void *user, mx_stats *out); // 0 = ok
bool mx_has_draft(const mx_engine *e);
void mx_free(mx_engine *e);

#ifdef __cplusplus
}
#endif
