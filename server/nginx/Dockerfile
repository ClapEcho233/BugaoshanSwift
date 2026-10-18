# 官方 NGINX Alpine 发行版仍链接 OpenSSL 3；重新构建以启用原生 ECH。
FROM nginx:1.31.7-alpine AS build
ARG NGINX_VERSION=1.31.7
ARG OPENSSL_VERSION=4.0.3
RUN apk add --no-cache build-base linux-headers perl pcre2-dev zlib-dev curl \
    && mkdir /src && cd /src \
    && curl -fsSLO https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz \
    && curl -fsSL https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz -o openssl.tar.gz \
    && curl -fsSL https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz.sha256 -o openssl.sha256 \
    && test "$(sha256sum openssl.tar.gz | cut -d ' ' -f 1)" = "$(awk '{print $1}' openssl.sha256)" \
    && tar xzf openssl.tar.gz && tar xzf nginx-${NGINX_VERSION}.tar.gz \
    && cd openssl-${OPENSSL_VERSION} \
    && ./Configure no-shared no-tests --prefix=/opt/openssl --libdir=lib --openssldir=/etc/ssl \
    && make -j4 && make install_sw \
    && cd /src/nginx-${NGINX_VERSION} \
    && ./configure --prefix=/etc/nginx --sbin-path=/usr/sbin/nginx \
       --conf-path=/etc/nginx/nginx.conf --pid-path=/var/run/nginx.pid \
       --error-log-path=/dev/stderr --http-log-path=/dev/stdout \
       --http-client-body-temp-path=/var/cache/nginx/client_temp \
       --http-proxy-temp-path=/var/cache/nginx/proxy_temp \
       --user=nginx --group=nginx --with-http_ssl_module --with-http_v2_module \
       --with-http_stub_status_module --with-threads \
       --with-cc-opt=-I/opt/openssl/include --with-ld-opt=-L/opt/openssl/lib \
    && make -j4

# 固定 lego 5.5.2 的发布摘要，避免构建时静默换版本。
FROM goacme/lego@sha256:1944e8c36055beec47c7de6f15202b41128be75eea0ffa257f0c14d93c5155fd AS lego
FROM nginx:1.31.7-alpine
COPY --from=build /src/nginx-1.31.7/objs/nginx /usr/sbin/nginx
COPY --from=build /opt/openssl/bin/openssl /usr/local/bin/openssl
COPY --from=lego /lego /usr/local/bin/lego
RUN apk add --no-cache pcre2 zlib python3 \
    && rm -f /etc/nginx/conf.d/default.conf \
    && nginx -V && openssl version && lego --version
