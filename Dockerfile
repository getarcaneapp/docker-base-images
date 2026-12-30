# syntax=docker/dockerfile:1

ARG BASE_IMAGE=gcr.io/distroless/static-debian13:nonroot

# Runtime deps (trimmed glibc + libdrm2 for host-mounted GPU tools) are
# assembled in an apt-enabled stage, then copied into the distroless base.
FROM debian:trixie-slim AS runtime-deps

RUN set -eu; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        libdrm2; \
    mkdir -p /runtime-root; \
    normalize_dest_path() ( \
        path="$1"; \
        case "${path}" in \
            /bin) printf '%s\n' /usr/bin ;; \
            /bin/*) printf '/usr/bin/%s\n' "${path#/bin/}" ;; \
            /sbin) printf '%s\n' /usr/sbin ;; \
            /sbin/*) printf '/usr/sbin/%s\n' "${path#/sbin/}" ;; \
            /lib) printf '%s\n' /usr/lib ;; \
            /lib/*) printf '/usr/lib/%s\n' "${path#/lib/}" ;; \
            /lib64) printf '%s\n' /usr/lib64 ;; \
            /lib64/*) printf '/usr/lib64/%s\n' "${path#/lib64/}" ;; \
            *) printf '%s\n' "${path}" ;; \
        esac; \
    ); \
    copy_path() ( \
        cur="$1"; \
        while :; do \
            if [ ! -e "${cur}" ] && [ ! -L "${cur}" ]; then \
                printf 'Missing runtime file: %s\n' "${cur}" >&2; \
                exit 1; \
            fi; \
            dest_path="$(normalize_dest_path "${cur}")"; \
            mkdir -p "/runtime-root$(dirname "${dest_path}")"; \
            if [ -L "${cur}" ]; then \
                if [ ! -L "/runtime-root${dest_path}" ]; then \
                    cp -a "${cur}" "/runtime-root${dest_path}"; \
                fi; \
                link_target="$(readlink "${cur}")"; \
                case "${link_target}" in \
                    /*) next="${link_target}" ;; \
                    *) next="$(dirname "${cur}")/${link_target}" ;; \
                esac; \
                next_dir="$(cd "$(dirname "${next}")" && pwd -P)"; \
                cur="${next_dir}/$(basename "${next}")"; \
            else \
                if [ ! -e "/runtime-root${dest_path}" ]; then \
                    cp -a "${cur}" "/runtime-root${dest_path}"; \
                fi; \
                break; \
            fi; \
        done; \
    ); \
    libdrm_path="$(dpkg-query -L libdrm2 | grep -E '/libdrm\.so\.2$' | head -n 1)"; \
    if [ -z "${libdrm_path}" ]; then \
        printf 'Missing libdrm.so.2\n' >&2; \
        exit 1; \
    fi; \
    ldd "${libdrm_path}" > /tmp/runtime-ldd; \
    if grep -q 'not found' /tmp/runtime-ldd; then \
        cat /tmp/runtime-ldd >&2; \
        exit 1; \
    fi; \
    awk '/=> \// { print $3 } /^[[:space:]]*\// { print $1 }' \
        /tmp/runtime-ldd > /tmp/runtime-libs; \
    while IFS= read -r lib; do copy_path "${lib}"; done < /tmp/runtime-libs; \
    for package in libc6 libdrm2; do \
        dpkg-query -L "${package}" > /tmp/runtime-package-files; \
        while IFS= read -r path; do \
            case "${path}" in \
                */gconv/*|*/libmvec.so*|*/libc_malloc_debug.so*|*/libmemusage.so*|*/libpcprofile.so*|*/libthread_db.so*|*/libBrokenLocale.so*|*/libnss_hesiod.so*|*/libnss_compat.so*|*/libnsl.so*) \
                    continue ;; \
            esac; \
            if [ -f "${path}" ] || [ -L "${path}" ]; then \
                copy_path "${path}"; \
            fi; \
        done < /tmp/runtime-package-files; \
    done

FROM ${BASE_IMAGE}

COPY --from=runtime-deps /runtime-root/ /
