// Stand-in for the OpenSSL 0.9.8 headers the MobileDevice SDK expects.
// The SDK headers only use these as opaque pointers; nothing here calls OpenSSL.
#pragma once
typedef struct ssl_st SSL;
typedef struct ssl_ctx_st SSL_CTX;
