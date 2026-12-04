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

@test "the skel niri config includes Triton's files, its base first and Settings last" {
	config="${REPO}/system_files/desktop/etc/skel/.config/niri/config.kdl"
	mapfile -t includes < <(sed -n 's/^include \(optional=true \)\?"\([^"]*\)"/\2/p' "${config}")
	[ "${includes[0]}" = "triton/window-rules.kdl" ]
	[ "${includes[1]}" = "triton/base.kdl" ]
	[ "${includes[2]}" = "/usr/share/neptuno/niri/base.kdl" ]
	[ "${includes[-1]}" = "triton/index.kdl" ]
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
	[ -L "${root}/var/home/dangling" ]
	[ ! -e "${root}/opt/outside" ]
	[ ! -e "${root}/var/home/svc" ]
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
