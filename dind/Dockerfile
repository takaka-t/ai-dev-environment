# The official rootless Docker-in-Docker image with two changes: pending Alpine
# security fixes, and the UID mapping.
#
# Stock image: the daemon is uid 1000, so uid 0 in project containers maps to the
# developer (uid 1000 in the dev container) and non-root users cannot write to
# the source tree. Here the daemon is uid 2000 and uid 1000 in project containers
# maps to uid 1000 outside, so a non-root uid 1000 can edit, build and test.
FROM docker:29.10.2-dind-rootless@sha256:e56c5ebc87cf108b571f65b11955793eeeda593c7ef40565e368a222c28f9ad9

USER root

# Security fixes released by Alpine after this image was built, pinned so that
# the build stays reproducible: it fails, rather than changing silently, once a
# version is gone from the repository. When that happens, move to a newer image
# digest and drop the versions it already includes. See docs/vulnerabilities.md.
RUN apk add --no-cache \
        busybox=1.38.0-r13 busybox-binsh=1.38.0-r13 ssl_client=1.38.0-r13 \
        shadow-libs=4.20.5-r0 shadow-subids=4.20.5-r0

RUN sed -i 's/^rootless:x:1000:1000:/rootless:x:2000:2000:/' /etc/passwd \
    && sed -i 's/^rootless:x:1000:/rootless:x:2000:/' /etc/group \
    && printf 'rootless:100000:999\nrootless:1000:1\nrootless:101000:64536\n' > /etc/subuid \
    && cp /etc/subuid /etc/subgid \
    && chown -R 2000:2000 /home/rootless \
    && grep -q '^rootless:x:2000:2000:' /etc/passwd
USER rootless
