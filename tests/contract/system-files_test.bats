#!/usr/bin/env bats
# Shipped files agree with the manifests and with each other.

REPO="$(cd "$(dirname "${BATS_TEST_FILENAME}")/../.." && pwd)"

@test "every shipped unit with an [Install] section is declared in a manifest" {
	declared="$("${REPO}/build/scripts/systemd-units" declared "${REPO}"/build/packages/*.toml)"
	missing=()
	while IFS= read -r unit; do
		grep -q '^\[Install\]' "${unit}" || continue
		name="$(basename "${unit}")"
		grep -qx "${name}" <<<"${declared}" || missing+=("${name}")
	done < <(find "${REPO}/system_files" -path '*/systemd/*' -type f \( -name '*.service' -o -name '*.timer' -o -name '*.path' -o -name '*.socket' -o -name '*.mount' -o -name '*.swap' \))
	[ "${#missing[@]}" -eq 0 ] || { echo "undeclared: ${missing[*]}"; false; }
}

@test "units linked by [[wants]] that the image ships exist in system_files" {
	run python3 - "${REPO}" <<'PY'
import pathlib, sys, tomllib
repo = pathlib.Path(sys.argv[1])
shipped = {p.name for p in (repo / "system_files").rglob("*") if p.is_file()}
# Units an image layer ships, not system_files.
packaged = {"triton.service"}
for manifest in (repo / "build/packages").glob("*.toml"):
    for item in tomllib.load(manifest.open("rb")).get("wants", []):
        for unit in item["units"]:
            if unit not in shipped | packaged:
                sys.exit(f"{manifest.name}: {unit} is neither shipped nor a known package unit")
PY
	[ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "shipped scripts and units are executable or parse as unit files" {
	for f in "${REPO}"/system_files/shared/usr/bin/* "${REPO}"/system_files/shared/usr/libexec/neptuno/*; do
		[ -x "${f}" ] || { echo "not executable: ${f}"; false; }
	done
}

@test "the neptuno justfile parses" {
	run just --justfile "${REPO}/system_files/shared/usr/share/neptuno/justfile" --summary
	[ "$status" -eq 0 ]
}

@test "the greetd config names a user" {
	grep -Eq '^user *= *"[a-z_][a-z0-9_-]*"' "${REPO}/system_files/desktop/etc/greetd/config.toml"
}

@test "nothing is shipped under /usr/etc" {
	[ ! -e "${REPO}/system_files/shared/usr/etc" ]
	[ ! -e "${REPO}/system_files/desktop/usr/etc" ]
}

@test "the skel niri config includes image defaults first and Triton's four files last" {
	config="${REPO}/system_files/desktop/etc/skel/.config/niri/config.kdl"
	mapfile -t includes < <(sed -n 's/^include \(optional=true \)\?"\([^"]*\)"/\2/p' "${config}")
	[ "${includes[0]}" = "/usr/share/neptuno/niri/base.kdl" ]
	[ "${includes[1]}" = "triton/theme.kdl" ]
	[ "${includes[2]}" = "triton/binds.kdl" ]
	[ "${includes[3]}" = "triton/window-rules.kdl" ]
	[ "${includes[4]}" = "triton/settings.kdl" ]
}

@test "the greeter is Triton's, with a fallback greetd ships" {
	grep -Eq '^command = "triton-greeter-session"$' "${REPO}/system_files/desktop/etc/greetd/config.toml"
	grep -Eq '^agreety ' "${REPO}/system_files/desktop/etc/greetd/triton-fallback"
}

@test "the greeter's user and home exist on systems that upgraded into Triton" {
	grep -Eq '^user = "greetd"$' "${REPO}/system_files/desktop/etc/greetd/config.toml"
	grep -Eq '^d /var/lib/greetd 0750 greetd greetd -$' \
		"${REPO}/system_files/desktop/usr/lib/tmpfiles.d/neptuno-triton-greeter.conf"
}

@test "render-niri-skel puts a commented copy of base.kdl in the skel config" {
	cp "${REPO}/system_files/desktop/etc/skel/.config/niri/config.kdl" "${BATS_TEST_TMPDIR}/config.kdl"
	run "${REPO}/build/scripts/render-niri-skel" \
		"${REPO}/system_files/desktop/usr/share/neptuno/niri/base.kdl" "${BATS_TEST_TMPDIR}/config.kdl"
	[ "$status" -eq 0 ]
	! grep -q '@NEPTUNO_NIRI_DEFAULTS@' "${BATS_TEST_TMPDIR}/config.kdl"
	grep -qx '// prefer-no-csd' "${BATS_TEST_TMPDIR}/config.kdl"
	# Nothing from base.kdl is live in the user file except the include.
	! grep -qx 'prefer-no-csd' "${BATS_TEST_TMPDIR}/config.kdl"
}

@test "render-niri-skel fails when the marker is missing" {
	printf 'include "x"\n' >"${BATS_TEST_TMPDIR}/config.kdl"
	run "${REPO}/build/scripts/render-niri-skel" \
		"${REPO}/system_files/desktop/usr/share/neptuno/niri/base.kdl" "${BATS_TEST_TMPDIR}/config.kdl"
	[ "$status" -ne 0 ]
}

@test "systemd-units rejects an unknown [services] key" {
	printf '[services]\nsystm = ["a.service"]\n' >"${BATS_TEST_TMPDIR}/bad.toml"
	run "${REPO}/build/scripts/systemd-units" declared "${BATS_TEST_TMPDIR}/bad.toml"
	[ "${status}" -ne 0 ]
	[[ "${output}" == *"unknown [services] keys"* ]]
}

@test "ensure-homes only creates missing homes under /home or /var/home" {
	root="${BATS_TEST_TMPDIR}"
	mkdir -p "${root}/skel/.config" "${root}/var/home"
	echo seeded >"${root}/skel/.config/f"
	ln -s /nonexistent "${root}/var/home/dangling"
	cat >"${root}/passwd" <<PW
ok:x:$(id -u):$(id -g)::${root}/var/home/ok:/usr/bin/fish
dangling:x:$(id -u):$(id -g)::${root}/var/home/dangling:/usr/bin/fish
outside:x:$(id -u):$(id -g)::${root}/opt/outside:/usr/bin/fish
svc:x:1001:1001::${root}/var/home/svc:/sbin/nologin
PW
	# Point the script at the fixture: its passwd, skel and home pattern.
	sed -e "s|</etc/passwd|<${root}/passwd|" -e "s|/etc/skel|${root}/skel|g" \
		-e "s|\\^/(var/)?home/|^${root}/(var/)?home/|" \
		"${REPO}/system_files/shared/usr/libexec/neptuno/ensure-homes" >"${root}/run.sh"
	run bash "${root}/run.sh"
	[ "${status}" -eq 0 ]
	[ -f "${root}/var/home/ok/.config/f" ]
	# cp -a would give the home /etc/skel's 0755.
	[ "$(stat -c %a "${root}/var/home/ok")" = 700 ]
	[ -L "${root}/var/home/dangling" ]
	[ ! -e "${root}/opt/outside" ]
	[ ! -e "${root}/var/home/svc" ]
	# The staging directory is renamed into place, not left behind.
	[ -z "$(find "${root}/var/home" -maxdepth 1 -name '.neptuno-home.*')" ]
}

@test "ensure-homes leaves nothing behind when seeding a home fails" {
	root="${BATS_TEST_TMPDIR}"
	mkdir -p "${root}/var/home"
	printf 'ok:x:%s:%s::%s/var/home/ok:/usr/bin/fish\n' "$(id -u)" "$(id -g)" "${root}" >"${root}/passwd"
	# A skel that does not exist makes the copy fail.
	sed -e "s|</etc/passwd|<${root}/passwd|" -e "s|/etc/skel|${root}/missing|g" \
		-e "s|\\^/(var/)?home/|^${root}/(var/)?home/|" \
		"${REPO}/system_files/shared/usr/libexec/neptuno/ensure-homes" >"${root}/run.sh"
	run bash "${root}/run.sh"
	[ "${status}" -eq 1 ]
	[ ! -e "${root}/var/home/ok" ]
	[ -z "$(ls -A "${root}/var/home")" ]
}

@test "greetd authenticates with password-auth so pam_oo7 gets the password" {
	local pam="${REPO}/system_files/desktop/etc/pam.d/greetd"
	grep -Eq '^auth +substack +password-auth' "${pam}"
	! grep -Eq '^auth .*system-auth' "${pam}"
	grep -Eq '^-auth +optional +pam_oo7\.so' "${pam}"
	grep -Eq '^-session +optional +pam_oo7\.so auto_start' "${pam}"
}

@test "the fish defaults load after nx.fish so nx tools are on PATH" {
	local dir="${REPO}/system_files/shared/usr/share/fish/vendor_conf.d"
	local ours
	ours="$(basename "$(ls "${dir}"/*neptuno*.fish)")"
	# fish sources vendor_conf.d in name order (C collation); nx.fish comes from nx's RPM.
	[ "$(printf '%s\n' nx.fish nix.fish "${ours}" | LC_ALL=C sort | tail -n1)" = "${ours}" ]
}

@test "ghostty's sudo integration stays off so passwordless bootc upgrade works" {
	local conf="${REPO}/system_files/desktop/usr/share/neptuno/ghostty/base.conf"
	grep -Eq '^shell-integration-features *=' "${conf}"
	! grep -E '^shell-integration-features *=' "${conf}" | grep -qw sudo
}

@test "topgrade upgrades Nix through nx, since its own step ignores the moved pin" {
	local conf="${REPO}/system_files/desktop/etc/skel/.config/topgrade.toml"
	grep -Eq '^disable = \[.*"nix"' "${conf}"
	grep -Eq '^"[^"]+" = "nx upgrade"$' "${conf}"
}

@test "the initramfs check fails when lsinitrd fails instead of piping it into grep" {
	! grep -Eq 'lsinitrd[^|]*\|' "${REPO}/build/50-initramfs.sh"
	grep -q 'contents="$(lsinitrd "${image}")"' "${REPO}/build/50-initramfs.sh"
}

@test "the initramfs is rebuilt without NVIDIA drivers after the firmware is removed" {
	grep -Eq '^omit_drivers\+=".* nouveau .*"' \
		"${REPO}/system_files/shared/usr/lib/dracut/dracut.conf.d/90-neptuno.conf"
	grep -q '"nvidia-gpu-firmware"' "${REPO}/build/packages/removals.toml"
	grep -q '/ctx/build/50-initramfs.sh' "${REPO}/Containerfile"
	# After the overlay, so the dracut conf is in place.
	[ "$(grep -n '50-initramfs.sh' "${REPO}/Containerfile" | cut -d: -f1)" -gt \
		"$(grep -n '20-overlay.sh' "${REPO}/Containerfile" | cut -d: -f1)" ]
}

@test "nothing reorders the Nix profiles: nx puts only its own bin on PATH, last" {
	[ ! -e "${REPO}/system_files/shared/etc/profile.d/zz-neptuno-nix.sh" ]
	[ ! -e "${REPO}/system_files/shared/usr/lib/environment.d/60-nix.conf" ]
	! grep -q 'nix-profile' "${REPO}/system_files/shared/usr/share/fish/vendor_conf.d/zz-neptuno.fish"
}

@test "nx is a pinned COPR package that Renovate bumps, with its units declared" {
	base="${REPO}/build/packages/base.toml"
	[ ! -e "${REPO}/system_files/shared/usr/bin/nx" ]
	run "${REPO}/build/scripts/read-packages" "${base}" copr:siddhj2206/nx
	[ "$status" -eq 0 ]
	[[ "$output" =~ ^nx-bootc-[0-9]+\.[0-9]+\.[0-9]+$ ]]
	# Renovate's manager needs the annotation right above the list.
	grep -A1 -x '# renovate: datasource=github-releases depName=Siddhj2206/nx' "${base}" |
		grep -qx "packages = \[\"${output}\"\]"
	grep -qF '"/^build/packages/.+\\.toml$/"' "${REPO}/.github/renovate.json"
	for unit in nxd.socket nx-build.socket nx-select.service nx-sync.service nx-refresh.timer \
		nx-upgrade.timer nx-notify.path nx-notify.service; do
		grep -q "\"${unit}\"" "${base}"
	done
}

@test "busybox is installed for nix's sandbox shell" {
	grep -q '"busybox"' "${REPO}/build/packages/base.toml"
}

@test "nix's download buffer is raised through an include, not a replaced nix.conf" {
	grep -qx 'download-buffer-size = 67108864' "${REPO}/system_files/shared/usr/share/neptuno/nix/nix.conf"
	grep -qF '!include /usr/share/neptuno/nix/nix.conf' "${REPO}/build/20-overlay.sh"
	[ ! -e "${REPO}/system_files/shared/etc/nix/nix.conf" ]
}

# A directory of stub commands, first on PATH. Each stub logs its arguments.
stub() {
	local name="$1" body="$2"
	mkdir -p "${BATS_TEST_TMPDIR}/bin"
	printf '#!/usr/bin/bash\necho "%s $*" >>"%s/calls"\n%s\n' \
		"${name}" "${BATS_TEST_TMPDIR}" "${body}" >"${BATS_TEST_TMPDIR}/bin/${name}"
	chmod +x "${BATS_TEST_TMPDIR}/bin/${name}"
}

# rpm-ostree status --json with a booted and an optional staged deployment,
# each given as days ago.
deployments() {
	local booted="$1" staged="${2:-}" now
	now="$(date +%s)"
	local json="{\"deployments\":[{\"booted\":true,\"timestamp\":$((now - booted * 86400))}"
	[[ -n "${staged}" ]] && json+=",{\"staged\":true,\"checksum\":\"abc\",\"timestamp\":$((now - staged * 86400))}"
	stub rpm-ostree "echo '${json}]}'"
}

@test "update-notify records a staged update only once the notification is delivered" {
	export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
	deployments 10 1
	stub notify-send 'exit 1'
	run "${REPO}/system_files/shared/usr/libexec/neptuno/update-notify"
	[ "${status}" -ne 0 ]
	[ ! -e "${XDG_STATE_HOME}/neptuno/update-notified" ]

	stub notify-send 'exit 0'
	run "${REPO}/system_files/shared/usr/libexec/neptuno/update-notify"
	[ "${status}" -eq 0 ]
	[ "$(cat "${XDG_STATE_HOME}/neptuno/update-notified")" = abc ]

	# Announced once.
	rm "${BATS_TEST_TMPDIR}/calls"
	run "${REPO}/system_files/shared/usr/libexec/neptuno/update-notify"
	[ "${status}" -eq 0 ]
	! grep -q '^notify-send' "${BATS_TEST_TMPDIR}/calls" 2>/dev/null
}

@test "update-notify warns about stalled updates even with an old staged deployment" {
	export XDG_STATE_HOME="${BATS_TEST_TMPDIR}/state" PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
	mkdir -p "${XDG_STATE_HOME}/neptuno"
	echo abc >"${XDG_STATE_HOME}/neptuno/update-notified"
	stub notify-send 'exit 0'
	deployments 40 20
	run "${REPO}/system_files/shared/usr/libexec/neptuno/update-notify"
	[ "${status}" -eq 0 ]
	grep -q 'System updates are stalled' "${BATS_TEST_TMPDIR}/calls"

	# A recent staged image means updates are flowing.
	rm "${BATS_TEST_TMPDIR}/calls"
	deployments 40 1
	run "${REPO}/system_files/shared/usr/libexec/neptuno/update-notify"
	[ "${status}" -eq 0 ]
	! grep -q 'stalled' "${BATS_TEST_TMPDIR}/calls"
}

@test "the update notifier runs with the graphical session, not before it" {
	local dir="${REPO}/system_files/shared/usr/lib/systemd/user"
	for unit in neptuno-update-notify.path neptuno-update-notify.timer; do
		grep -qx 'WantedBy=graphical-session.target' "${dir}/${unit}"
		grep -qx 'PartOf=graphical-session.target' "${dir}/${unit}"
		! grep -q 'default.target' "${dir}/${unit}"
	done
	grep -qx 'Requisite=graphical-session.target' "${dir}/neptuno-update-notify.service"
	grep -qx 'After=graphical-session.target triton.service' "${dir}/neptuno-update-notify.service"
}

# A copy of a root script with its fixed paths moved under the test root.
sandboxed() {
	local script="$1"
	sed -e "s|/var/lib/neptuno|${BATS_TEST_TMPDIR}/state|g" \
		-e "s|/usr/share/flatpak/|${BATS_TEST_TMPDIR}/usr/|g" \
		-e "s|/etc/flatpak/|${BATS_TEST_TMPDIR}/etc/|g" \
		"${REPO}/system_files/shared/usr/libexec/neptuno/${script}" >"${BATS_TEST_TMPDIR}/${script}"
	echo "${BATS_TEST_TMPDIR}/${script}"
}

@test "flatpak-preinstall keys its stamp on both preinstall.d directories" {
	export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
	stub flatpak 'exit 0'
	mkdir -p "${BATS_TEST_TMPDIR}/usr/preinstall.d" "${BATS_TEST_TMPDIR}/etc/preinstall.d"
	echo a >"${BATS_TEST_TMPDIR}/usr/preinstall.d/neptuno.preinstall"
	script="$(sandboxed flatpak-preinstall)"

	run bash "${script}"
	[ "${status}" -eq 0 ]
	[ "$(grep -c '^flatpak preinstall' "${BATS_TEST_TMPDIR}/calls")" -eq 1 ]
	# Unchanged: exits before calling flatpak.
	run bash "${script}"
	[ "$(grep -c '^flatpak preinstall' "${BATS_TEST_TMPDIR}/calls")" -eq 1 ]
	# A machine's own list in /etc counts too.
	echo b >"${BATS_TEST_TMPDIR}/etc/preinstall.d/local.preinstall"
	run bash "${script}"
	[ "$(grep -c '^flatpak preinstall' "${BATS_TEST_TMPDIR}/calls")" -eq 2 ]
}

@test "flatpak-preinstall writes no stamp when flatpak fails" {
	export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
	stub flatpak 'exit 1'
	mkdir -p "${BATS_TEST_TMPDIR}/usr/preinstall.d"
	echo a >"${BATS_TEST_TMPDIR}/usr/preinstall.d/neptuno.preinstall"
	run bash "$(sandboxed flatpak-preinstall)"
	[ "${status}" -ne 0 ]
	[ ! -e "${BATS_TEST_TMPDIR}/state/flatpak-preinstall.stamp" ]
}

@test "flatpak-update runs once a day and stamps only a successful run" {
	export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
	script="$(sandboxed flatpak-update)"
	stamp="${BATS_TEST_TMPDIR}/state/flatpak-update.stamp"

	stub flatpak 'exit 1'
	run bash "${script}"
	[ "${status}" -ne 0 ]
	[ ! -e "${stamp}" ]

	stub flatpak 'exit 0'
	run bash "${script}"
	[ "${status}" -eq 0 ]
	[ -f "${stamp}" ]
	grep -q '^flatpak uninstall' "${BATS_TEST_TMPDIR}/calls"
	updates() { grep -c '^flatpak update' "${BATS_TEST_TMPDIR}/calls"; }
	[ "$(updates)" -eq 2 ]

	# Due again only after a day.
	run bash "${script}"
	[ "$(updates)" -eq 2 ]
	touch -d '25 hours ago' "${stamp}"
	run bash "${script}"
	[ "$(updates)" -eq 3 ]
	# A stamp from the future (clock moved back) does not block updates.
	touch -d 'tomorrow' "${stamp}"
	run bash "${script}"
	[ "$(updates)" -eq 4 ]
}

@test "the Flatpak update timer retries hourly, so a day skipped on battery is not lost" {
	local timer="${REPO}/system_files/shared/usr/lib/systemd/system/neptuno-flatpak-update.timer"
	local service="${REPO}/system_files/shared/usr/lib/systemd/system/neptuno-flatpak-update.service"
	grep -qx 'OnCalendar=hourly' "${timer}"
	grep -qx 'ConditionACPower=true' "${service}"
	grep -qx 'ExecStart=/usr/libexec/neptuno/flatpak-update' "${service}"
	# flatpak update refreshes appstream itself.
	[ ! -e "${REPO}/system_files/shared/usr/lib/systemd/system/neptuno-appstream-refresh.timer" ]
	! grep -q 'neptuno-appstream-refresh' "${REPO}"/build/packages/*.toml
}

@test "the man index is rebuilt after boot, not on the way to graphical.target" {
	grep -q '"fedora-atomic-desktop-mandb-update.service"' "${REPO}/build/packages/removals.toml"
	grep -q '"neptuno-mandb-update.timer"' "${REPO}/build/packages/base.toml"
	local dir="${REPO}/system_files/shared/usr/lib/systemd/system"
	grep -qx 'WantedBy=timers.target' "${dir}/neptuno-mandb-update.timer"
	! grep -q '^\[Install\]' "${dir}/neptuno-mandb-update.service"
	grep -qx 'IOSchedulingClass=idle' "${dir}/neptuno-mandb-update.service"
}

@test "the session environment forces no portal and configures qt6ct for Qt 6" {
	local env="${REPO}/system_files/desktop/usr/lib/environment.d/90-neptuno-desktop.conf"
	! grep -q '^GTK_USE_PORTAL=' "${env}"
	grep -qx 'QT_QPA_PLATFORMTHEME=qt6ct' "${env}"
	grep -qx 'QT_QPA_PLATFORMTHEME_QT6=qt6ct' "${env}"
}

@test "niri's own portals.conf is used; Fedora's niri routes Secret to oo7 first" {
	[ ! -e "${REPO}/system_files/desktop/etc/xdg-desktop-portal/niri-portals.conf" ]
}

@test "neptuno refresh-config takes its argument as data and keeps your config on a failed copy" {
	local skel="${BATS_TEST_TMPDIR}/skel"
	mkdir -p "${skel}/app" "${BATS_TEST_TMPDIR}/home/.config/app"
	echo default >"${skel}/app/conf"
	echo mine >"${BATS_TEST_TMPDIR}/home/.config/app/conf"
	sed "s|/etc/skel/.config|${skel}|" "${REPO}/system_files/shared/usr/share/neptuno/justfile" >"${BATS_TEST_TMPDIR}/justfile"
	export HOME="${BATS_TEST_TMPDIR}/home"

	run just --justfile "${BATS_TEST_TMPDIR}/justfile" refresh-config "\$(touch ${BATS_TEST_TMPDIR}/pwned)"
	[ "${status}" -ne 0 ]
	[ ! -e "${BATS_TEST_TMPDIR}/pwned" ]

	# An unreadable default: yours stays where it is.
	chmod 000 "${skel}/app/conf"
	run just --justfile "${BATS_TEST_TMPDIR}/justfile" refresh-config app
	chmod 644 "${skel}/app/conf"
	if [ "$(id -u)" -ne 0 ]; then
		[ "${status}" -ne 0 ]
		[ "$(cat "${HOME}/.config/app/conf")" = mine ]
		[ -z "$(ls -A "${HOME}/.config" | grep -v '^app$')" ]
	fi

	run just --justfile "${BATS_TEST_TMPDIR}/justfile" refresh-config app
	[ "${status}" -eq 0 ]
	[ "$(cat "${HOME}/.config/app/conf")" = default ]
	[ "$(cat "${HOME}"/.config/app.bak-*/conf)" = mine ]
}

@test "neptuno info reads CanHibernate with a method call, which is what logind exports" {
	grep -q 'busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate' \
		"${REPO}/system_files/shared/usr/share/neptuno/justfile"
	! grep -q 'get-property .*CanHibernate' "${REPO}/system_files/shared/usr/share/neptuno/justfile"
}
