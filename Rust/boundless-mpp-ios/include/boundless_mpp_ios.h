#ifndef BOUNDLESS_MPP_IOS_H
#define BOUNDLESS_MPP_IOS_H

#ifdef __cplusplus
extern "C" {
#endif

char *boundless_mpp_version(void);

char *boundless_mpp_complete_json(
    const char *endpoint_url,
    const char *tempo_rpc_url,
    const char *signer_key_hex,
    const char *request_body_json
);

void boundless_mpp_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* BOUNDLESS_MPP_IOS_H */
