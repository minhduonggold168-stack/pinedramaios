#ifndef PINEPOCKET_CORE_H
#define PINEPOCKET_CORE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void pinepocket_string_free(char *ptr);

char *pinepocket_system_prompt_v2(void);
char *pinepocket_sanitize_url(const char *url);
char *pinepocket_evaluate_navigation(
    const char *url,
    const char *profile,
    const char *allowlist_json,
    bool allow_http_override,
    bool https_failed
);
char *pinepocket_compile_content_rules(const char *profile, const char *extra_domains_json);
char *pinepocket_frame_browser_content(const char *source_url, const char *raw_content, uint32_t max_chars);

char *pinepocket_opsec_policy(const char *profile);
char *pinepocket_scrub_text(const char *text);
char *pinepocket_evaluate_hygiene(const char *snapshot_json);

char *pinepocket_guard_check(const char *text);
char *pinepocket_evaluate_approval(const char *action_kind, const char *target, const char *profile);
char *pinepocket_check_sandbox_scope(const char *sandbox_root, const char *candidate_path);
char *pinepocket_budget_check(const char *system_prompt, uint32_t num_ctx, uint32_t retries_used);
char *pinepocket_validate_model_json(const char *task_type, const char *content);
char *pinepocket_route_tool_intent(const char *prompt);

char *pinepocket_memory_arbitrate(const char *snapshot_json);
char *pinepocket_self_heal(const char *error_kind, uint32_t attempt_used, const char *params_json);

char *pinepocket_validate_mcp_endpoint(
    const char *config_json,
    const char *profile,
    bool has_keychain_token
);
char *pinepocket_build_mcp_call(
    uint64_t request_id,
    const char *tool_name,
    const char *args_json,
    const char *profile,
    bool authorized_scope,
    const char *sandbox
);
char *pinepocket_frame_mcp_response(const char *tool_name, const char *raw_response, uint32_t max_chars);

char *pinepocket_sha256_file(const char *path);
char *pinepocket_scrub_image_file(const char *input_path, const char *output_path);
char *pinepocket_inspect_media_file(const char *path);

char *pinepocket_store_record_receipt(const char *db_path, const char *input_json);
char *pinepocket_store_list_receipts(const char *db_path, uint32_t limit);
char *pinepocket_store_verify_receipts(const char *db_path, const char *ids_json);
char *pinepocket_store_upsert_asset(const char *db_path, const char *asset_json);
char *pinepocket_store_record_step(const char *db_path, const char *step_json);
char *pinepocket_store_snapshot(const char *db_path);

#ifdef __cplusplus
}
#endif

#endif /* PINEPOCKET_CORE_H */
