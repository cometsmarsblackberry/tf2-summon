# MGE Logs writes one log per MGE duel and uploads it to an MGE log site. It is
# built from source from a fork of mgetf/mge-logs (tag v0.6-summon4). The fork
# tells the Summon plugin about each upload, so the reservation page can list
# the duels, keeps the !log command quiet on maps without MGE arenas, logs class
# changes and score changes during a duel, and keeps one log per duel across
# the rounds of a 2v2 duel.
FROM ubuntu:22.04 AS mge-logs-source
WORKDIR /mge-logs
ARG MGE_LOGS_COMMIT=702dd95125c96bbe107f7b0b611edafaecfc35c3
ARG MGE_LOGS_CHECKSUM=1d6d77cb12109288db5876cbd4883e9b71816d3af599e38e6774c474ed630ab1
ADD --checksum=sha256:${MGE_LOGS_CHECKSUM} https://github.com/cometsmarsblackberry/mge-logs/archive/${MGE_LOGS_COMMIT}.tar.gz /tmp/mge-logs.tar.gz
RUN tar -xzf /tmp/mge-logs.tar.gz --strip-components=1


# Compile the Summon and Map Downloader plugins from the summon repository's
# plugin sources (the summon-plugin build context, pinned in docker-bake.hcl),
# MGE Logs from the source above, and Bomb Path Picker from third_party/, with
# the SourceMod compiler and includes installed in the image.
FROM tf2-summon-competitive-assets AS summon-plugins

USER root
WORKDIR /summon-plugins

# Includes for Summon's optional logs.tf and demos.tf upload forwards, matching
# the F2 plugin release and demos.tf commit installed in competitive-assets.
ARG LOGSTF_INC_VERSION=20260717-1784284363049
ARG LOGSTF_INC_CHECKSUM=b6db02a3cda283215db7059cf3a58e05c928520e29e4507ace2f9307ccb5d95a
ADD --checksum=sha256:${LOGSTF_INC_CHECKSUM} https://raw.githubusercontent.com/F2/F2s-sourcemod-plugins/${LOGSTF_INC_VERSION}/logstf/logstf.inc include/logstf.inc
ARG DEMOSTF_INC_COMMIT=467a8858e642729c2bdbc769a28c7d450a2c1123
ARG DEMOSTF_INC_CHECKSUM=b5a2b2957b3ce5db3c3b67d64326ea7df005e1e8b58ccc086c694f2faed2b52c
ADD --checksum=sha256:${DEMOSTF_INC_CHECKSUM} https://codeberg.org/demostf/plugin/raw/commit/${DEMOSTF_INC_COMMIT}/include/demostf.inc include/demostf.inc

COPY --from=summon-plugin scripting/ scripting/
COPY --from=mge-logs-source /mge-logs/scripting/ mge-logs/scripting/
COPY third_party/tf2_bombpathpicker/addons/sourcemod/scripting/ tf2_bombpathpicker/scripting/

# Without summon.inc, mapdownloader.sp silently compiles in standalone mode and
# ignores the reservation owner's map change requests. MGE Logs is compiled with
# the image's includes first, so it uses the installed MGEMod's mge.inc rather
# than the copy MGE Logs bundles.
RUN set -Eeuo pipefail; \
    test -f scripting/include/summon.inc; \
    mkdir -p plugins; \
    for plugin in summon mapdownloader; do \
      "${SERVER_DIR}/tf/addons/sourcemod/scripting/spcomp" \
        -i"${SERVER_DIR}/tf/addons/sourcemod/scripting/include" \
        -iinclude \
        -iscripting/include \
        -o"plugins/${plugin}.smx" \
        "scripting/${plugin}.sp"; \
    done; \
    "${SERVER_DIR}/tf/addons/sourcemod/scripting/spcomp" \
      -i"${SERVER_DIR}/tf/addons/sourcemod/scripting/include" \
      -imge-logs/scripting/include \
      -oplugins/mge_logs.smx \
      mge-logs/scripting/mge_logs.sp; \
    "${SERVER_DIR}/tf/addons/sourcemod/scripting/spcomp" \
      -i"${SERVER_DIR}/tf/addons/sourcemod/scripting/include" \
      -oplugins/tf2_bombpathpicker.smx \
      tf2_bombpathpicker/scripting/tf2_bombpathpicker.sp


FROM tf2-summon-competitive-assets

LABEL org.opencontainers.image.title="tf2-summon" \
      org.opencontainers.image.description="Team Fortress 2 reservation server image for Summon" \
      org.opencontainers.image.source="https://github.com/cometsmarsblackberry/tf2-summon" \
      org.opencontainers.image.url="https://github.com/cometsmarsblackberry/tf2-summon" \
      org.opencontainers.image.licenses="MIT"

# Disable SourceMod's map rotation; Summon controls the server lifecycle.
RUN mv "${SERVER_DIR}/tf/addons/sourcemod/plugins/nextmap.smx" "${SERVER_DIR}/tf/addons/sourcemod/plugins/disabled/"

ENV DEMOS_TF_APIKEY=
ENV LOGS_TF_APIKEY=
ENV MGE_LOGS_ENABLED=1
ENV MGE_LOGS_UPLOAD_URL=
ENV MGE_LOGS_APIKEY=

# The compiled Summon plugins and these checked-in plugins and configs are the
# Summon-specific final overlay.
COPY --from=summon-plugins --chown=tf2 /summon-plugins/plugins/ ${SERVER_DIR}/tf/addons/sourcemod/plugins/
COPY --from=mge-logs-source --chown=tf2 /mge-logs/translations/mge_logs.phrases.txt ${SERVER_DIR}/tf/addons/sourcemod/translations/
COPY --from=mge-logs-source --chown=tf2 /mge-logs/scripting/mge_logs.sp ${SERVER_DIR}/tf/addons/sourcemod/scripting/
COPY --from=mge-logs-source --chown=tf2 /mge-logs/scripting/include/mge_logs.inc ${SERVER_DIR}/tf/addons/sourcemod/scripting/include/
COPY --chown=tf2 plugins/ ${SERVER_DIR}/tf/addons/sourcemod/plugins/
COPY --chown=tf2 sourcemod/configs/ ${SERVER_DIR}/tf/addons/sourcemod/configs/
COPY cfg/ ${SERVER_DIR}/tf/cfg/

# Bomb Path Picker lets players choose the robots' bomb path between Mann vs.
# Machine waves with !bpp. Its source, map path data, translations, and default
# config are release 2.2, unmodified.
COPY --chown=tf2 third_party/tf2_bombpathpicker/addons/sourcemod/ ${SERVER_DIR}/tf/addons/sourcemod/
COPY third_party/tf2_bombpathpicker/cfg/ ${SERVER_DIR}/tf/cfg/

# License texts, third-party notices, and source locations for the bundled
# software.
COPY LICENSE THIRD_PARTY_NOTICES.md /usr/share/doc/tf2-summon/
COPY licenses/ /usr/share/doc/tf2-summon/licenses/

ARG SRCDS_EXEC=srcds_run
ARG TF2_SERVER_ARCH=i386
ARG TF2_SERVER_VERSION=unknown

ENV SRCDS_EXEC=${SRCDS_EXEC}

LABEL tf2.server.architecture="${TF2_SERVER_ARCH}" \
      tf2.server.version="${TF2_SERVER_VERSION}"
