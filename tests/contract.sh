#!/usr/bin/env bash
set -Eeuo pipefail

image_name="${1:-tf2-summon:local}"
server_arch="${2:-i386}"
container_name="tf2-summon-contract-${RANDOM}-$$"
container_runtime="${CONTAINER_RUNTIME:-docker}"
summon_exact="${SUMMON_EXACT:-0}"
expect_sigsegv="${EXPECT_SIGSEGV:-0}"
rcon_password="summon-rcon-test"
wait_status_file=""

case "${server_arch}" in
  i386)
    srcds_exec=srcds_run
    server_binary=/home/tf2/server/srcds_linux
    elf_class=1
    ;;
  amd64)
    srcds_exec=srcds_run_64
    server_binary=/home/tf2/server/srcds_linux64
    elf_class=2
    ;;
  *)
    echo "Server architecture must be i386 or amd64" >&2
    exit 1
    ;;
esac

report_failure() {
  local status="$1"
  local line="$2"
  local command="$3"

  trap - ERR
  echo "Image contract failed with status ${status} at line ${line}: ${command}" >&2
  if "${container_runtime}" container inspect "${container_name}" >/dev/null 2>&1; then
    "${container_runtime}" logs "${container_name}" >&2 || true
  fi
  exit "${status}"
}

case "${summon_exact}" in
  0)
    port_args=(-p 27015/tcp -p 27015/udp -p 27020/udp)
    enable_fake_ip=0
    ;;
  1)
    port_args=(-p 27015:27015/tcp -p 27015:27015/udp -p 27020:27020/udp)
    enable_fake_ip=1
    ;;
  *)
    echo "SUMMON_EXACT must be 0 or 1" >&2
    exit 1
    ;;
esac

case "${expect_sigsegv}" in
  0 | 1) ;;
  *)
    echo "EXPECT_SIGSEGV must be 0 or 1" >&2
    exit 1
    ;;
esac

command -v "${container_runtime}" >/dev/null 2>&1 || {
  echo "Container runtime not found: ${container_runtime}" >&2
  exit 1
}

cleanup() {
  "${container_runtime}" rm -f "${container_name}" >/dev/null 2>&1 || true
  if [ -n "${wait_status_file}" ]; then
    rm -f "${wait_status_file}"
  fi
}
trap 'report_failure "$?" "$LINENO" "$BASH_COMMAND"' ERR
trap cleanup EXIT

test "$("${container_runtime}" image inspect --format '{{.Config.User}}' "${image_name}")" = "tf2"
test "$("${container_runtime}" image inspect --format '{{.Config.WorkingDir}}' "${image_name}")" = "/home/tf2/server"
test "$("${container_runtime}" image inspect --format '{{json .Config.Entrypoint}}' "${image_name}")" = '["./entrypoint.sh"]'
test "$("${container_runtime}" image inspect --format '{{json .Config.Cmd}}' "${image_name}")" = '["+sv_pure","1","+map","cp_badlands","+maxplayers","24"]'
test "$("${container_runtime}" image inspect --format '{{index .Config.Labels "tf2.server.architecture"}}' "${image_name}")" = "${server_arch}"
image_tf2_server_version="$(
  "${container_runtime}" image inspect \
    --format '{{index .Config.Labels "tf2.server.version"}}' "${image_name}"
)"
if [[ ! "${image_tf2_server_version}" =~ ^(unknown|[1-9][0-9]*)$ ]]; then
  echo "Invalid tf2.server.version image label: ${image_tf2_server_version}" >&2
  exit 1
fi
if [ -n "${TF2_SERVER_VERSION:-}" ]; then
  test "${image_tf2_server_version}" = "${TF2_SERVER_VERSION}"
fi
image_sigsegv_release="$(
  "${container_runtime}" image inspect \
    --format '{{index .Config.Labels "tf2.server.sigsegv"}}' "${image_name}"
)"
if [ "${expect_sigsegv}" = 1 ]; then
  test -n "${image_sigsegv_release}"
else
  test -z "${image_sigsegv_release}"
fi
"${container_runtime}" image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${image_name}" \
  | grep -Fxq "SRCDS_EXEC=${srcds_exec}"
"${container_runtime}" image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${image_name}" \
  | grep -Fxq "SUMMON_START_MAP="

# The quoted script expands variables inside the container, not in this shell.
# shellcheck disable=SC2016
"${container_runtime}" run --rm --entrypoint bash \
  -e EXPECTED_SERVER_BINARY="${server_binary}" \
  -e EXPECTED_ELF_CLASS="${elf_class}" \
  -e EXPECTED_TF2_SERVER_VERSION="${image_tf2_server_version}" \
  -e EXPECTED_SIGSEGV="${expect_sigsegv}" \
  "${image_name}" -lc '
  set -Eeuo pipefail
  trap "status=\$?; echo \"Static image contract failed at line \${LINENO}: \${BASH_COMMAND}\" >&2; exit \${status}" ERR

  test -x /home/tf2/server/rcon
  test -x "${EXPECTED_SERVER_BINARY}"
  command -v awk >/dev/null
  command -v od >/dev/null
  command -v setsid >/dev/null
  command -v timeout >/dev/null
  command -v wget >/dev/null
  test "$(od -An -t u1 -j 4 -N 1 "${EXPECTED_SERVER_BINARY}" | tr -d " ")" = "${EXPECTED_ELF_CLASS}"
  test -e /home/tf2/.steam/sdk64/steamclient.so
  test -d /home/tf2/server/tf
  # The downloaded server files and steamcmd keep a fixed timestamp and the app
  # manifest no install time, so their layers are the same in every build until
  # Valve changes them.
  test "$(stat -c %Y "${EXPECTED_SERVER_BINARY}")" = 0
  test "$(stat -c %Y /home/tf2/server/tf/steam.inf)" = 0
  test "$(stat -c %Y /home/tf2/.steam/sdk64/steamclient.so)" = 0
  grep -Eq "^[[:space:]]*\"LastUpdated\"[[:space:]]+\"0\"" /home/tf2/server/steamapps/appmanifest_232250.acf
  installed_tf2_server_version="$(
    sed -n "s/^ServerVersion=//p" /home/tf2/server/tf/steam.inf | tr -d "\r"
  )"
  test -n "${installed_tf2_server_version}"
  if [ "${EXPECTED_TF2_SERVER_VERSION}" != unknown ]; then
    test "${installed_tf2_server_version}" = "${EXPECTED_TF2_SERVER_VERSION}"
  fi
  test -f /home/tf2/server/tf/maps/cp_badlands.bsp
  test "$(find /home/tf2/server/tf/maps -maxdepth 1 -type f -name "*.bsp" | wc -l)" -eq 1
  test -f /home/tf2/server/tf/addons/metamod.vdf
  test -d /home/tf2/server/tf/addons/sourcemod
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/summon.smx
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/mapdownloader.smx
  test -f /home/tf2/server/tf/addons/sourcemod/configs/summon_owner_commands.cfg
  grep -Fqx "    \"changelevel\"" /home/tf2/server/tf/addons/sourcemod/configs/summon_owner_commands.cfg
  test -f /home/tf2/server/tf/addons/sourcemod/extensions/rip.ext.so
  test -f /home/tf2/server/tf/cfg/summon_reset.cfg
  test -f /home/tf2/server/tf/cfg/rgl_6s_5cp_match_half1.cfg
  test ! -e /home/tf2/server/tf/cfg/rgl_6s_5cp_match.cfg
  test ! -e /home/tf2/server/tf/cfg/rgl_6s_koth_match.cfg
  test ! -e /home/tf2/server/tf/cfg/rgl_mm_5cp_cup.cfg
  test -f /home/tf2/server/tf/cfg/etf2l_6v6_5cp.cfg
  # The image is built without the FBTF configs when fbtf.tf is unreachable.
  if compgen -G "/home/tf2/server/tf/cfg/fbtf_*.cfg" >/dev/null; then
    test -f /home/tf2/server/tf/cfg/fbtf_6v6_5cp.cfg
  else
    echo "::warning::The image has no FBTF configs. The FBTF step of the image build log says why."
  fi
  test -f /home/tf2/server/tf/cfg/ozfortress_6v6_5cp.cfg
  test ! -e /home/tf2/server/tf/cfg/ozfortress_sc.cfg
  test -f /home/tf2/server/tf/cfg/ultitrio_match.cfg
  test -f /home/tf2/server/tf/cfg/afc_6s_5cp_match_pro.cfg
  test -f /home/tf2/server/tf/cfg/af_HL_koth.cfg
  test -f /home/tf2/server/tf/cfg/af_whitelist_HL.txt
  test -f /home/tf2/server/tf/cfg/cltf2_4s_koth.cfg
  for cfg in 1v1mge 2v2mge; do
    grep -q "^sm_whitelist_id [0-9]" "/home/tf2/server/tf/cfg/${cfg}.cfg"
  done
  grep -q "^sm_whitelist_id [0-9]" /home/tf2/server/tf/cfg/kotf.cfg
  test -f /home/tf2/server/tf/cfg/tfarena_6v6_5cp.cfg
  test -f /home/tf2/server/tf/cfg/ufl_base.cfg
  test -z "$(grep -l "^servercfg[[:space:]]" /home/tf2/server/tf/cfg/*.cfg || true)"
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/spells_blocker.smx
  # Summon holds map changes for SourceTV viewers itself.
  test ! -e /home/tf2/server/tf/addons/sourcemod/plugins/waitforstv.smx
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/mge.smx
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/mge_config_downloader.smx
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/mge_logs.smx
  test -f /home/tf2/server/tf/addons/sourcemod/translations/mge_logs.phrases.txt
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/tf2_bombpathpicker.smx
  test -f /home/tf2/server/tf/addons/sourcemod/scripting/tf2_bombpathpicker.sp
  test -f /home/tf2/server/tf/addons/sourcemod/data/tf2_bombpathpicker.cfg
  test -f /home/tf2/server/tf/addons/sourcemod/translations/tf2_bombpathpicker.phrases.txt
  test -f /home/tf2/server/tf/cfg/sourcemod/tf2_bombpathpicker.cfg
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/disabled/nextmap.smx
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/disabled/config_checker.smx
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/disabled/rglupdater.smx
  test -f /home/tf2/server/tf/addons/sourcemod/translations/demo_check.phrases.txt
  test -f /home/tf2/server/tf/addons/sourcemod/gamedata/p4sstime.txt
  for plugin in soap_tf2dm soap_tournament; do
    test -f "/home/tf2/server/tf/addons/sourcemod/plugins/disabled/${plugin}.smx"
    test ! -e "/home/tf2/server/tf/addons/sourcemod/plugins/${plugin}.smx"
  done

  sigsegv_extensions=/home/tf2/server/tf/addons/sourcemod/extensions
  if [ "${EXPECTED_SIGSEGV}" = 1 ]; then
    test -f "${sigsegv_extensions}/sigsegv-optimize-only.autoload"
    test -f "${sigsegv_extensions}/sigsegv-optimize-only.ext.2.tf2.so"
    test -f "${sigsegv_extensions}/x64/sigsegv-optimize-only.ext.2.tf2.so"
    test -d /home/tf2/server/tf/addons/sourcemod/gamedata/sigsegv
    test -f /home/tf2/server/tf/cfg/sigsegv_convars.cfg
  else
    test ! -e "${sigsegv_extensions}/sigsegv-optimize-only.autoload"
    test ! -e /home/tf2/server/tf/cfg/sigsegv_convars.cfg
  fi

  notices_dir=/usr/share/doc/tf2-summon
  test -f "${notices_dir}/LICENSE"
  test -f "${notices_dir}/THIRD_PARTY_NOTICES.md"
  test -f /home/tf2/server/tf/addons/sourcemod/LICENSE.txt
  grep -oE "licenses/[A-Za-z0-9._-]+" "${notices_dir}/THIRD_PARTY_NOTICES.md" \
    | sort -u >/tmp/notice-licenses
  test -s /tmp/notice-licenses
  while IFS= read -r license; do
    test -f "${notices_dir}/${license}"
  done </tmp/notice-licenses

  ldd /home/tf2/server/rcon | tee /tmp/rcon-ldd
  if grep -Fq "not found" /tmp/rcon-ldd; then
    echo "rcon has unresolved shared libraries" >&2
    exit 1
  fi

  cfg_list="$(sh -lc "ls -1 /home/tf2/server/tf/cfg/*.cfg 2>/dev/null || true")"
  grep -Fq "/home/tf2/server/tf/cfg/summon_reset.cfg" <<<"${cfg_list}"
  grep -Fq "/home/tf2/server/tf/cfg/rgl_6s_5cp_match_half1.cfg" <<<"${cfg_list}"
'

"${container_runtime}" run -d \
  --name "${container_name}" \
  --rm \
  "${port_args[@]}" \
  -e SERVER_PASSWORD=join-test \
  -e RCON_PASSWORD="${rcon_password}" \
  -e STV_PASSWORD=stv-test \
  -e 'SERVER_HOSTNAME=Summon Contract Test' \
  -e STV_NAME=SourceTV \
  -e 'STV_TITLE=Summon Contract SourceTV' \
  -e ENABLE_FAKE_IP="${enable_fake_ip}" \
  -e DOWNLOAD_URL=https://fastdl.example.invalid/ \
  -e SM_MAP_DOWNLOAD_BASE=https://fastdl.example.invalid/maps/ \
  -e DEMOS_TF_APIKEY= \
  -e LOGS_TF_APIKEY= \
  -e MOTD_URL=https://example.invalid/motd/contract \
  -e 'SM_ADMINS=STEAM_0:1:12345,STEAM_0:0:67890' \
  "${image_name}" \
  +map cp_badlands >/dev/null

rcon=(
  "${container_runtime}" exec "${container_name}"
  /home/tf2/server/rcon
  -H 127.0.0.1
  -p 27015
  -P "${rcon_password}"
)

deadline=$((SECONDS + 60))
status_output=""
until status_output="$("${rcon[@]}" status 2>/dev/null)"; do
  if (( SECONDS >= deadline )); then
    "${container_runtime}" logs "${container_name}" >&2 || true
    echo "RCON did not become ready within 60 seconds" >&2
    exit 1
  fi
  sleep 1
done

grep -Fq "hostname: Summon Contract Test" <<<"${status_output}"
grep -Eq 'map[[:space:]]*:[[:space:]]*cp_badlands' <<<"${status_output}"

# SourceTV starts with the first map, so fixstvslot never reloads it. RCON
# answers only after server.cfg has run, and fixstvslot reloads one second
# after server.cfg turns tv_enable on, so a reload would have started by now.
sleep 3
tv_status_output="$("${rcon[@]}" tv_status)"
grep -Eq '^Online ' <<<"${tv_status_output}"
grep -Fq 'Local Slots 32,' <<<"${tv_status_output}"
if "${container_runtime}" exec "${container_name}" \
  grep -rFq FixSTVSlot /home/tf2/server/tf/addons/sourcemod/logs/; then
  echo "fixstvslot reloaded the map at boot" >&2
  exit 1
fi

# Confirm that the configured wrapper launched the requested SRCDS ELF rather
# than merely carrying both server architectures in the image.
# shellcheck disable=SC2016
"${container_runtime}" exec "${container_name}" bash -lc '
  expected_binary="$1"
  for process_exe in /proc/[0-9]*/exe; do
    if [ "$(readlink "${process_exe}" 2>/dev/null || true)" = "${expected_binary}" ]; then
      exit 0
    fi
  done
  echo "Running SRCDS process not found: ${expected_binary}" >&2
  exit 1
' bash "${server_binary}"

plugin_output="$("${rcon[@]}" 'sm plugins list')"
grep -Fqi 'Summon' <<<"${plugin_output}"
grep -Fqi 'Map Downloader' <<<"${plugin_output}"
grep -Fq 'MGE Config Auto-Downloader' <<<"${plugin_output}"
# MGE Logs is built from the fork pinned in the Dockerfile.
grep -Fq '"MGE Logs" (0.6-summon4)' <<<"${plugin_output}"
grep -Fq '"mge_logs_enabled" = "1"' <<<"$("${rcon[@]}" 'mge_logs_enabled')"
grep -Fq '"mge_logs_upload" = "1"' <<<"$("${rcon[@]}" 'mge_logs_upload')"
# Bomb Path Picker is compiled from the release in third_party/. Its menu is
# for Mann vs. Machine only, and the contract server runs cp_badlands.
grep -Fq '"[TF2] Bomb Path Picker" (2.2)' <<<"${plugin_output}"
grep -Fq 'its not MvM' <<<"$("${rcon[@]}" 'sm_bpp')"
# StAC's bundled native dependencies are only available on 32-bit servers.
if [ "${server_arch}" = i386 ]; then
  grep -Eq '^ *[0-9]+ "[^"]*StAC' <<<"${plugin_output}"
  # The statistical aim checks only log. The other checks still ban.
  grep -Fq '"stac_max_aimsnap_detections" = "0"' <<<"$("${rcon[@]}" 'stac_max_aimsnap_detections')"
  grep -Fq '"stac_max_psilent_detections" = "0"' <<<"$("${rcon[@]}" 'stac_max_psilent_detections')"
  grep -Fq '"stac_max_fakeang_detections" = "5"' <<<"$("${rcon[@]}" 'stac_max_fakeang_detections')"
fi
# The MGE configs load their whitelist with sm_whitelist_id.
grep -Fq 'whitelist.tf downloader' <<<"${plugin_output}"
# With sync on, the downloader would replace the image's MGEMod configs with
# MGEMod's master branch.
grep -Fq '"mgemod_autodownload_sync" = "0"' <<<"$("${rcon[@]}" 'mgemod_autodownload_sync')"
# SOAP DM runs only under a competitive config. Without tournament mode no one
# readies up, so it would never unload.
if grep -Fqi 'SOAP' <<<"${plugin_output}"; then
  echo "SOAP DM is loaded without a competitive config" >&2
  exit 1
fi

if [ "${expect_sigsegv}" = 1 ]; then
  extension_output="$("${rcon[@]}" 'sm exts list')"
  grep -Eq '^\[[0-9]+\] sigsegv ' <<<"${extension_output}"

  # A TF2 update can move code that the extension patches. The affected mods
  # then report FAILED instead of loading.
  mods_output="$("${rcon[@]}" 'sig_list_mods')"
  if grep -Fq FAILED <<<"${mods_output}"; then
    echo "sigsegv mods failed to load:" >&2
    echo "${mods_output}" >&2
    exit 1
  fi
  for mod in SendProp_Optimize Virtual_Call_Optimize Attributes_Optimize Input_Optimize SmokeStack_FS_Thrash; do
    grep -Eq "[[:space:]]${mod}[[:space:]]+OK[[:space:]]" <<<"${mods_output}"
  done
  for mod in Func_Optimize HLTV_Optimize Idle_Optimize Filesystem_Optimize; do
    grep -Eq "[[:space:]]${mod}[[:space:]]+DISABLED[[:space:]]" <<<"${mods_output}"
  done
  grep -Fq '"sig_network_threads" = "1"' <<<"$("${rcon[@]}" 'sig_network_threads')"

  # Bots and SourceTV run the extension's threaded entity packing every tick.
  # After a TF2 update, mismatched engine structures crash the server here.
  "${rcon[@]}" 'mp_tournament 0; tf_bot_join_after_player 0; tf_bot_quota_mode normal; tf_bot_quota 12' >/dev/null
  sleep 30
  grep -Eq 'players[[:space:]]*:[[:space:]]*0 humans, 1[2-9] bots' <<<"$("${rcon[@]}" status)"
  "${rcon[@]}" 'tf_bot_quota 0; tf_bot_kick all; mp_tournament 1' >/dev/null
fi

owner_commands_output="$("${rcon[@]}" 'sm_summon_reload_owner_commands')"
grep -Eq 'Loaded [1-9][0-9]* reservation-owner commands\.' <<<"${owner_commands_output}"

"${rcon[@]}" 'sm_reserve_owner "76561198000000000"' >/dev/null
"${rcon[@]}" 'sm_reserve_owner_name "Contract Owner"' >/dev/null
"${rcon[@]}" 'sm_reserve_number "42"' >/dev/null
"${rcon[@]}" 'sm_reserve_ends_at "2000000000"' >/dev/null
"${rcon[@]}" 'sm_reserve_backend_url "https://example.invalid"' >/dev/null
"${rcon[@]}" 'sm_reserve_api_key "contract-key"' >/dev/null

# The Summon agent's RCON gateway gives reservation owners' remote tools,
# such as lobby sites, a restricted RCON with the owner-command allowlist. It
# reaches the game server's own RCON through bash's /dev/tcp inside the
# container.
"${container_runtime}" exec "${container_name}" bash -c 'exec 3<>/dev/tcp/127.0.0.1/27015'
gateway() {
  "${rcon[@]}" "sm_summon_rcon_command 76561198000000000 $1"
}
gateway_ok() {
  grep -Fq 'SUMMON_OWNER_COMMAND_RESULT OK' <<<"$(gateway "$1")"
}
gateway_refuses() {
  grep -Fq "SUMMON_OWNER_COMMAND_RESULT ERROR $2" <<<"$(gateway "$1")"
}
gateway_ok status
# Lobby sites check a server with hostname, status, users, maxplayers, and
# tv_status. These can be read but not changed.
gateway_ok hostname
grep -Fq '"hostname" = ' <<<"$(gateway hostname)"
gateway_ok users
grep -Fq '"maxplayers" is "' <<<"$(gateway maxplayers)"
grep -Fq -- '--- SourceTV Status ---' <<<"$(gateway tv_status)"
gateway_refuses 'hostname renamed' invalid_arguments
gateway_refuses 'users 1' invalid_arguments
gateway_refuses 'maxplayers 32' invalid_arguments
gateway_refuses 'tv_status 1' invalid_arguments
# They also look for their map in "maps *". Summon answers in the engine's
# format with the maps on disk and the backend's catalog. This test has no
# backend, so only the startup map is listed.
maps_output="$(gateway 'maps *')"
grep -Fq 'SUMMON_OWNER_COMMAND_RESULT OK' <<<"${maps_output}"
grep -Fq 'PENDING:   (fs) cp_badlands' <<<"${maps_output}"
grep -Fq 'PENDING:   (fs) cp_badlands' <<<"$(gateway 'maps BADLANDS')"
if grep -Fq 'PENDING:' <<<"$(gateway 'maps koth_')"; then
  echo "maps listed a map that does not match" >&2
  exit 1
fi
gateway_refuses 'maps cp_ badlands' invalid_arguments
gateway_ok 'mp_timelimit'
gateway_ok 'say Contract test'
gateway_ok 'kickid STEAM_0:1:12345'
# Owners may let players pick the bomb path during a Mann vs. Machine wave.
gateway_ok 'tf2_bpp_allow_midwave 1'
grep -Fq '"tf2_bpp_allow_midwave" = "1"' <<<"$("${rcon[@]}" tf2_bpp_allow_midwave)"
"${rcon[@]}" 'tf2_bpp_allow_midwave 0' >/dev/null
# They may also change how many players can defend, up to the 10 that fit.
gateway_ok 'tf_mvm_defenders_team_size 10'
grep -Fq '"tf_mvm_defenders_team_size" = "10"' \
  <<<"$("${rcon[@]}" tf_mvm_defenders_team_size)"
gateway_ok 'tf_mvm_defenders_team_size'
for size in 0 11 6.5 '"6 7"' '6 7'; do
  gateway_refuses "tf_mvm_defenders_team_size ${size}" invalid_arguments
done
"${rcon[@]}" 'tf_mvm_defenders_team_size 6' >/dev/null
# Summon's wave, cash, and mission commands need a Mann vs. Machine map, and
# this test has none.
for command in 'sm_wave 1' sm_wave_start sm_wave_restart 'sm_addcash 100' \
  'sm_removecash 100' sm_collect_cash sm_panic sm_kill_tank sm_mission; do
  grep -Fq 'only works on Mann vs. Machine maps' <<<"$("${rcon[@]}" "${command}")"
done
gateway_refuses 'rcon_password changed' command_not_allowed
gateway_refuses 'sm plugins list' command_not_allowed
gateway_refuses 'exec server' unknown_config
gateway_refuses 'sv_password ""' invalid_arguments
gateway_refuses 'log off' invalid_arguments
# Log packets come from the server's own address, so receivers need a
# reservation whose address is public.
grep -Fq 'need a reservation with direct connections' \
  <<<"$(gateway 'logaddress_add 203.0.113.5:27500')"
"${rcon[@]}" 'sm_reserve_direct_connect 1' >/dev/null
gateway_refuses 'logaddress_add 127.0.0.1:27500' invalid_arguments
gateway_refuses 'logaddress_add 10.0.0.1:27500' invalid_arguments
gateway_refuses 'logaddress_add example.invalid:27500' invalid_arguments
gateway_refuses 'logaddress_add localhost:27500' invalid_arguments
gateway_refuses 'logaddress_add bad_name.example.com:27500' invalid_arguments
gateway_refuses 'logaddress_add logs.example.com:70000' invalid_arguments
gateway_refuses 'logaddress_add logs.example.com:27500 extra' invalid_arguments
# A host name is looked up in the background, and the engine only gets the
# address. This name has no address, so nothing is added, and the delete
# stops the lookup or finds no receiver, whichever comes first.
grep -Fq 'Looking up logs.example.com.' \
  <<<"$(gateway 'logaddress_add logs.example.com:27500')"
gateway_ok 'logaddress_del logs.example.com:27500'
gateway_ok 'logaddress_add 203.0.113.5:27500'
grep -Fq '203.0.113.5:27500' <<<"$(gateway logaddress_list)"
for receiver in 2 3 4; do
  gateway_ok "logaddress_add 203.0.113.${receiver}:27500"
done
gateway_refuses 'logaddress_add 203.0.113.9:27500' invalid_arguments
gateway_ok logaddress_delall
gateway_ok 'logaddress_add 203.0.113.9:27500'
gateway_ok logaddress_delall
stv_userid="$("${rcon[@]}" status | sed -n 's/^# *\([0-9][0-9]*\) "SourceTV".*/\1/p')"
[ -n "${stv_userid}" ]
gateway_refuses "kickid ${stv_userid}" invalid_arguments
# The web console shares the allowlist. Run over RCON, a command prints its
# output after the plugin's result marker, so the web console and the RCON
# gateway mask the addresses in status themselves.
owner_status="$("${rcon[@]}" 'sm_summon_owner_command 76561198000000000 status')"
grep -Fq 'SUMMON_OWNER_COMMAND_RESULT OK' <<<"${owner_status}"
grep -Fq '"SourceTV"' <<<"$(sed -n '/SUMMON_OWNER_COMMAND_RESULT OK/,$p' <<<"${owner_status}")"

"${rcon[@]}" 'sm_config etf2l_6v6_5cp' >/dev/null
plugin_output="$("${rcon[@]}" 'sm plugins list')"
grep -Fq 'SOAP TF2 Deathmatch' <<<"${plugin_output}"
grep -Fq 'SOAP Tournament' <<<"${plugin_output}"
"${container_runtime}" exec "${container_name}" \
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/soap_tournament.smx

# RGL's plugins run only under RGL configs, including roundtimer_override,
# which RGL configs load from plugins/disabled/. Under RGL, the engine's
# SourceTV map-change protection stays on as RGL's config sets it. Summon
# turns it off under the other leagues' configs, which also set it.
"${rcon[@]}" 'sm_config rgl_6s_5cp_match_half1' >/dev/null
plugin_output="$("${rcon[@]}" 'sm plugins list')"
grep -Fq 'RGL.gg QoL Tweaks' <<<"${plugin_output}"
grep -Fq 'Demo Check (No Discord)' <<<"${plugin_output}"
grep -Fq 'Roundtimer Override' <<<"${plugin_output}"
grep -Fq '"tv_delaymapchange_protect" = "1"' <<<"$("${rcon[@]}" tv_delaymapchange_protect)"

"${rcon[@]}" 'sm_config etf2l_6v6_5cp' >/dev/null
plugin_output="$("${rcon[@]}" 'sm plugins list')"
if grep -Eq 'RGL\.gg|Config Checker|Demo Check|"Updater"|Roundtimer Override' <<<"${plugin_output}"; then
  echo "RGL plugins are still loaded under an ETF2L config" >&2
  exit 1
fi
grep -Fq '"tv_delaymapchange_protect" = "0"' <<<"$("${rcon[@]}" tv_delaymapchange_protect)"
"${container_runtime}" exec "${container_name}" \
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/disabled/rglqol.smx

# soap_tf2dm refuses to load on MGE maps, so the MGE configs disable SOAP.
"${rcon[@]}" 'sm_config 1v1mge' >/dev/null
if grep -Fqi 'SOAP' <<<"$("${rcon[@]}" 'sm plugins list')"; then
  echo "SOAP DM is still loaded under an MGE config" >&2
  exit 1
fi
"${container_runtime}" exec "${container_name}" \
  test -f /home/tf2/server/tf/addons/sourcemod/plugins/disabled/soap_tournament.smx

"${rcon[@]}" 'sm_config etf2l_6v6_5cp' >/dev/null
# summon_reset also restores settings that owners can change and no league
# config sets.
"${rcon[@]}" 'sv_friction 2; tf_bot_difficulty 3; tf_mvm_defenders_team_size 8' >/dev/null
# Summon removes bots on a reset, including one outside the quota, which the
# config's tf_bot_quota 0 leaves. SourceTV is a bot too and must stay.
"${rcon[@]}" 'tf_bot_add 1 soldier red easy ContractBot noquota' >/dev/null
deadline=$((SECONDS + 30))
until grep -Fq '"ContractBot"' <<<"$("${rcon[@]}" status)"; do
  if (( SECONDS >= deadline )); then
    echo "The test bot did not join within 30 seconds" >&2
    exit 1
  fi
  sleep 1
done
"${rcon[@]}" 'sm_config summon_reset' >/dev/null
if grep -Fqi 'SOAP' <<<"$("${rcon[@]}" 'sm plugins list')"; then
  echo "SOAP DM is still loaded after summon_reset" >&2
  exit 1
fi
grep -Fq '"sv_friction" = "4"' <<<"$("${rcon[@]}" sv_friction)"
grep -Fq '"tf_mvm_defenders_team_size" = "6"' \
  <<<"$("${rcon[@]}" tf_mvm_defenders_team_size)"
grep -Fq '"tf_bot_difficulty" = "1"' <<<"$("${rcon[@]}" tf_bot_difficulty)"
deadline=$((SECONDS + 30))
while grep -Fq '"ContractBot"' <<<"$("${rcon[@]}" status)"; do
  if (( SECONDS >= deadline )); then
    echo "summon_reset did not remove the test bot within 30 seconds" >&2
    exit 1
  fi
  sleep 1
done
grep -Fq '"SourceTV"' <<<"$("${rcon[@]}" status)"

# The owner-command allowlist offers sv_cheats. With cheats on, every player
# can create entities and run scripts, and on a Valve map such as this one
# those can run any server command. Summon must block that while cheats are
# on and afterwards, until the map changes. The first check shows that a
# script reaches the server console when nothing blocks it.
"${container_runtime}" exec "${container_name}" \
  grep -Fqx '    "sv_cheats"' /home/tf2/server/tf/addons/sourcemod/configs/summon_owner_commands.cfg
"${rcon[@]}" 'script SendToServerConsole("mp_chattime 11")' >/dev/null
grep -Fq '"mp_chattime" = "11"' <<<"$("${rcon[@]}" mp_chattime)"
cheats_output="$("${rcon[@]}" 'sm_summon_owner_command 76561198000000000 sv_cheats 1')"
grep -Fq 'SUMMON_OWNER_COMMAND_RESULT OK' <<<"${cheats_output}"
grep -Fq '"sv_cheats" = "1"' <<<"$("${rcon[@]}" sv_cheats)"
"${rcon[@]}" 'sv_allow_point_servercommand official' >/dev/null
"${rcon[@]}" 'script SendToServerConsole("mp_chattime 12")' >/dev/null
grep -Fq '"mp_chattime" = "11"' <<<"$("${rcon[@]}" mp_chattime)"
# Owner commands share a one-second cooldown.
sleep 2
"${rcon[@]}" 'sm_summon_owner_command 76561198000000000 sv_cheats 0' >/dev/null
grep -Fq '"sv_cheats" = "0"' <<<"$("${rcon[@]}" sv_cheats)"
"${rcon[@]}" 'script SendToServerConsole("mp_chattime 13")' >/dev/null
grep -Fq '"mp_chattime" = "11"' <<<"$("${rcon[@]}" mp_chattime)"
"${rcon[@]}" 'mp_chattime 10' >/dev/null
# On 32-bit servers, StAC stops itself when cheats are turned on. Summon
# reloads it afterwards. The 64-bit image lacks StAC's native dependencies.
if [ "${server_arch}" = i386 ]; then
  stac_output="$("${rcon[@]}" 'sm plugins list')"
  grep -Eq '^ *[0-9]+ "[^"]*StAC' <<<"${stac_output}"
  grep -Fq '"stac_max_aimsnap_detections" = "0"' <<<"$("${rcon[@]}" 'stac_max_aimsnap_detections')"
  grep -Fq '"stac_max_psilent_detections" = "0"' <<<"$("${rcon[@]}" 'stac_max_psilent_detections')"
fi

# The quoted script expands variables inside the container, not in this shell.
# shellcheck disable=SC2016
"${container_runtime}" exec "${container_name}" bash -lc '
  set -Eeuo pipefail
  trap "status=\$?; echo \"Runtime configuration contract failed at line \${LINENO}: \${BASH_COMMAND}\" >&2; exit \${status}" ERR
  grep -Fq "hostname \"Summon Contract Test\"" /home/tf2/server/tf/cfg/server.cfg
  grep -Fq "rcon_password \"summon-rcon-test\"" /home/tf2/server/tf/cfg/server.cfg
  grep -Fq "tv_name \"SourceTV\"" /home/tf2/server/tf/cfg/server.cfg
  grep -Fq "tv_title \"Summon Contract SourceTV\"" /home/tf2/server/tf/cfg/server.cfg
  grep -Fq "tv_password \"stv-test\"" /home/tf2/server/tf/cfg/server.cfg
  grep -Fq "sm_cvar sm_map_download_base \"https://fastdl.example.invalid/maps/\"" /home/tf2/server/tf/cfg/server.cfg
  test -f /home/tf2/server/tf/cfg/sourcemod/sm_autoreload.cfg
  test ! -e /home/tf2/server/tf/cfg/sm_autoreload.cfg
  test -f /home/tf2/server/tf/cfg/sourcemod/mgemod_config_downloader.cfg
  test ! -e /home/tf2/server/tf/cfg/tf2_bombpathpicker.cfg
  if grep -Fq "tf2_bombpathpicker" /home/tf2/server/tf/addons/sourcemod/logs/errors_*.log 2>/dev/null; then
    echo "Bomb Path Picker reported an error" >&2
    exit 1
  fi
  # The first map start must already see sync off.
  if grep -Fq "Syncing MGE config" /home/tf2/server/tf/addons/sourcemod/logs/L*.log; then
    echo "MGE Config Downloader synced a config from GitHub" >&2
    exit 1
  fi
  grep -Fxq "https://example.invalid/motd/contract" /home/tf2/server/tf/cfg/motd.txt
  grep -Fq "motdfile_text \"cfg/motd_text.txt\"" /home/tf2/server/tf/cfg/server.cfg
  grep -Fxq "Reserve your own server at example.invalid" /home/tf2/server/tf/cfg/motd_text.txt
  grep -Fq "\"STEAM_0:1:12345\" \"99:z\"" /home/tf2/server/tf/addons/sourcemod/configs/admins_simple.ini
  grep -Fq "\"STEAM_0:0:67890\" \"99:z\"" /home/tf2/server/tf/addons/sourcemod/configs/admins_simple.ini
  test -d /home/tf2/server/tf/addons/sourcemod/logs
  test -d /home/tf2/server/tf/logs
  for plugin in soap_tf2dm soap_tournament; do
    test -f "/home/tf2/server/tf/addons/sourcemod/plugins/disabled/${plugin}.smx"
    test ! -e "/home/tf2/server/tf/addons/sourcemod/plugins/${plugin}.smx"
  done
'

# Reproduce the pinned client's unbounded authentication wait. The entrypoint
# must keep PID 1's shutdown bounded even when its best-effort RCON helper hangs.
# The quoted script expands SERVER_DIR inside the container, not in this shell.
# shellcheck disable=SC2016
"${container_runtime}" exec "${container_name}" bash -lc '
  mv "${SERVER_DIR}/rcon" "${SERVER_DIR}/rcon-real"
  printf "#!/bin/sh\nsleep 60\n" > "${SERVER_DIR}/rcon"
  chmod 755 "${SERVER_DIR}/rcon"
'

wait_status_file="$(mktemp)"
"${container_runtime}" wait "${container_name}" >"${wait_status_file}" &
wait_pid=$!
"${container_runtime}" stop -t 10 "${container_name}" >/dev/null
wait "${wait_pid}"
wait_status="$(cat "${wait_status_file}")"
if [ "${wait_status}" != "0" ]; then
  echo "Container returned status ${wait_status} after graceful stop" >&2
  "${container_runtime}" logs "${container_name}" >&2 || true
  exit 1
fi
rm -f "${wait_status_file}"
wait_status_file=""

deadline=$((SECONDS + 10))
while "${container_runtime}" container inspect "${container_name}" >/dev/null 2>&1; do
  if (( SECONDS >= deadline )); then
    echo "Container was not removed after graceful stop" >&2
    exit 1
  fi
  sleep 1
done

trap - EXIT
echo "Image contract passed with ${container_runtime} (server_arch=${server_arch}, SUMMON_EXACT=${summon_exact}, EXPECT_SIGSEGV=${expect_sigsegv}): ${image_name}"
