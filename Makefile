# every session has to run export $(tmux show-env) -> make a command to automate these 3 steps

HOSTNAME = $(shell hostname)
USERNAME = $(shell whoami)
# FOO ?= "bar" # this represents ||= in ruby

NIX_FILES = $(shell find . -name '*.nix' -type f)

ifndef HOSTNAME
 $(error Hostname unknown)
endif

# The config now evaluates PURELY (no --impure). Impure bits removed: nixGL.auto's
# builtins.currentTime (modules/functions/wrap-nix-gl.nix) and xremap's absolute-path
# readFile (users/izelnakri). Two payoffs:
#   1. nixGL.auto's currentTime changed the nixGL wrapper derivations on EVERY invocation,
#      so all ~13 wrapNixGL'd packages rebuilt on every `switch`. Gone now -> real per-switch
#      time saved on the build side.
#   2. Pure eval = reproducible, and a prerequisite for remote/distributed builds & CI.
# Note: pure eval does NOT shortcut the ~28s toplevel evaluation itself — Nix's flake eval
# cache doesn't cache the NixOS module fixpoint (measured). That 28s is inherent to the size
# of this config (~30M values). Re-add --impure below if you reintroduce impurity.

# sudo make -C ~/.config/home-manager switch:
switch:
	nixos-rebuild switch --flake .#${HOSTNAME} -L
	# nixos-rebuild switch --flake .#${HOSTNAME} -L --impure

module-dev:
	nixos-rebuild switch --override-input nixpkgs ~/Github/nixpkgs --flake .#${HOSTNAME} -L
	# nixos-rebuild switch --override-input nixpkgs ~/Github/nixpkgs --flake .#${HOSTNAME} -L --impure


boot:
	nixos-rebuild boot --use-remote-sudo --flake .#${HOSTNAME} -L
	# nixos-rebuild boot --use-remote-sudo --flake .#${HOSTNAME} -L --impure

test:
	nixos-rebuild test --use-remote-sudo --flake .#${HOSTNAME} -L
	# nixos-rebuild test --use-remote-sudo --flake .#${HOSTNAME} -L --impure

update:
	nix flake update

upgrade:
	make update && make home-switch

# Was --impure for nixGL.auto's builtins.currentTime; now pure (nixGL neutralized on NixOS).
home-switch:
	home-manager switch --flake .
	# home-manager --impure switch --flake .

new-rage-identity:
	@echo "Generating new SSH key for Nix secrets..."
	ssh-keygen -t ed25519 -f ~/.ssh/nix-secrets -C "Nix secrets" -N ""

# Only check-in the secrets.nix.age on git where I have the public key of ~/.ssh/nix-secrets
encrypt:
	@echo "Encrypting secrets.nix..."
	rage -e -i ~/.ssh/nix-secrets secrets.nix -o secrets.nix.age

# Only check-in the secrets.nix.age on git where I have the public key of ~/.ssh/nix-secrets
decrypt:
	@echo "Decrypting secrets.nix.age..."
	rage -d -i ~/.ssh/nix-secrets secrets.nix.age -o output.nix

# First we need to add "secrets/sample-secret".publicKeys = [ nixSecretsSSHPublicKey ] then run this:
create-sample-secret:
	rm secrets/sample-secret.age
	ragenix --identity ~/.ssh/nix-secrets -e secrets/sample-secret.age # saved cyphertext to secrets/sample-secret.age
	make encrypt
	# Then add it to: age.secrets.example-secret.file = ../secrets/secret1.age; then reference is config.age.secrets.example-secret.path

decrypt-sample-secret-file: decrypt
	rage -d -i ~/.ssh/nix-secrets secrets/sample-secret.age -o


# TODO: Read more in depth
# disko:
# 	nix run github:nix-community/disko -- --mode disko /tmp/disk-config.nix # NOTE: mode is mount/format/disko(both)

# TODO: read more nixos-anywhere then, build a simple nginx server with it as an example on scaleway

# foo:
# 	echo ${BAR}

# deploy
#   make update && nix run .nix run .#apps.nixinate.$1

# --- Raspberry Pi 4 (izels-pi4) ----------------------------------------------
# make pi4-image                  -> ./result-izels-pi4-ext4/sd-image/*.img (uncompressed; built natively
#                                    on an ARM machine like the Pi, cross-compiled on x86_64)
# sudo make pi4-flash DEV=/dev/sdX -> write the built image to a *removable, unmounted* disk
#                                    (no build here: don't run nix build as root)
# make pi4-inspect                -> print partition table, extlinux.conf, config.txt of the image
# make pi4-deploy                 -> from x86_64: cross-build izels-pi4 and push it over SSH (nixinate)
#                                    (on the Pi itself: sudo nixos-rebuild switch --flake .#izels-pi4)
# make run-pi4 [ARGS=...]         -> test the image: static checks + 2 parallel QEMU VMs (raspi4b runs the real
#                                    U-Boot -> extlinux -> kernel; virt A72x4/8G boots it to login + system checks)
# make run-pi4 ARGS="--ssh izels-pi4" -> the same system checks + HDMI/Wi-Fi/RAM on the real Pi (seconds)
#   more ARGS: --tier uboot|system  --reboot  --full  --keep  --run 'CMD'  --password PW   (scripts/run-pi4.ts)
# make pi4-check                  -> static image checks only (partition flag, bootcmd, extlinux, DTB): seconds
# make pi4-vm [ARGS=--full]       -> interactive serial console (virt, or raspi4b with --full); Ctrl-A X quits
#   (also: `deno run -A scripts/run-pi4.ts ...` with the tools on PATH)
# ROOTFS=btrfs selects the btrfs-root image (izels-pi4-image-btrfs); default ext4. The Pi runs the
# full btrfs image (hosts/izels-pi4: pi4.rootFs = "btrfs"); if you flash ext4, set "ext4" there before deploying.
ROOTFS ?= ext4
# ROOTFS=btrfs-full: the btrfs image + DisplayLink + Sunshine/Moonlight (izels-pi4-image-full).
PI4_RESULT = $(if $(filter btrfs-full,$(ROOTFS)),result-izels-pi4-full,$(if $(filter btrfs,$(ROOTFS)),result-izels-pi4-btrfs,result-izels-pi4-ext4))
PI4_IMG = $(wildcard $(PI4_RESULT)/sd-image/*.img)

pi4-image:
	nix build .#izels-pi4-image-ext4 -o result-izels-pi4-ext4 -L

pi4-image-btrfs:
	nix build .#izels-pi4-image-btrfs -o result-izels-pi4-btrfs -L

pi4-image-btrfs-full:
	nix build .#izels-pi4-image-full -o result-izels-pi4-full -L

# The USB copy (scripts/pi4-usb-backup.sh): the full image with the USB drive's own labels.
pi4-image-usb:
	nix build .#izels-pi4-image-usb -o result-izels-pi4-usb -L

# The encrypted layout on a disk (modules/raspberry-pi/encryption.nix, scripts/pi4-encrypt.sh):
#   sudo make pi4-encrypt DEV=/dev/sda                the USB drive
#   sudo make pi4-encrypt DEV=/dev/mmcblk0 DISK=sd    the SD card, with the Pi booted off the USB drive
# Builds both systems for that disk + the layout's disko scripts (modules/disk.nix) as you (not
# root: the repo is yours), then writes the disk.
DISK ?= usb
PI4_ENC = .\#nixosConfigurations.izels-pi4-$(DISK)
pi4-encrypt:
	@test -n "$(DEV)" || { echo "usage: sudo make pi4-encrypt DEV=/dev/sdX [DISK=usb|sd]"; exit 1; }
	$(if $(SUDO_USER),sudo -u $(SUDO_USER)) nix build --max-jobs 1 --cores 4 -o result-pi4-$(DISK)-encrypted \
	  $(PI4_ENC)-encrypted.config.system.build.toplevel $(PI4_ENC)-unlock.config.system.build.toplevel \
	  $(PI4_ENC)-encrypted.config.system.build.diskoScript $(PI4_ENC)-unlock.config.system.build.mountScript
	bash scripts/pi4-encrypt.sh $(DEV) $(DISK) $$(for i in "" -1 -2 -3; do readlink -f result-pi4-$(DISK)-encrypted$$i; done)

# Such a disk brought up to this config, keeping everything on it (both systems as new generations;
# asks for the disk password once): sudo make pi4-encrypt-update DEV=/dev/sda [DISK=usb|sd]
pi4-encrypt-update:
	@test -n "$(DEV)" || { echo "usage: sudo make pi4-encrypt-update DEV=/dev/sdX [DISK=usb|sd]"; exit 1; }
	$(if $(SUDO_USER),sudo -u $(SUDO_USER)) nix build --max-jobs 1 --cores 4 -o result-pi4-$(DISK)-update \
	  $(PI4_ENC)-encrypted.config.system.build.toplevel $(PI4_ENC)-unlock.config.system.build.toplevel \
	  $(PI4_ENC)-encrypted.config.system.build.mountScript $(PI4_ENC)-unlock.config.system.build.mountScript
	bash scripts/pi4-encrypt-update.sh $(DEV) $(DISK) $$(for i in "" -1 -2 -3; do readlink -f result-pi4-$(DISK)-update$$i; done)

# On the Pi: sudo make pi4-usb-backup DEV=/dev/sda   (image + identity + /home; boots without the card)
pi4-usb-backup:
	@test -n "$(DEV)" || { echo "usage: sudo make pi4-usb-backup DEV=/dev/sdX"; exit 1; }
	bash scripts/pi4-usb-backup.sh $(wildcard result-izels-pi4-usb/sd-image/*.img) $(DEV)

pi4-flash:
	@test -n "$(PI4_IMG)" || { echo "no $(ROOTFS) image, run: make pi4-image$(if $(filter btrfs btrfs-full,$(ROOTFS)),-$(ROOTFS),)"; exit 1; }
	@echo "flashing $(ROOTFS) image: $(PI4_IMG)"
	@test -n "$(DEV)" || { echo "usage: sudo make pi4-flash DEV=/dev/sdX"; exit 1; }
	@test "$$(lsblk -dno RM $(DEV))" = 1 || { echo "$(DEV) is not removable, refusing"; exit 1; }
	@test "$$(lsblk -bdno SIZE $(DEV))" != 0 || { echo "no card in $(DEV) (size 0): push it fully into the reader"; exit 1; }
	@! lsblk -no MOUNTPOINTS $(DEV) | grep -q . || { echo "$(DEV) has mounted partitions, refusing"; exit 1; }
	lsblk -o NAME,SIZE,MODEL,TRAN $(DEV)
	@# The Pi's identity (Bluetooth bonds, Tailscale node, SSH host key, Wi-Fi networks) from the
	@# old card onto the new one: a reflash doesn't undo pairing/joining (scripts/pi4-identity.sh).
	bash scripts/pi4-identity.sh save $(DEV)
	dd if=$(PI4_IMG) of=$(DEV) bs=4M conv=fsync oflag=direct status=progress
	sync
	partprobe $(DEV) || true
	udevadm settle || true
	lsblk -o NAME,SIZE,LABEL,FSTYPE $(DEV)
	bash scripts/pi4-identity.sh restore $(DEV)
	@$(MAKE) --no-print-directory pi4-tailscale-key DEV=$(DEV)

# Tailscale auto-join: decrypt secrets/tailscale-authkey.age (your age identity) straight onto the
# card's FAT partition; the Pi joins your tailnet on first boot and then deletes it. The plaintext
# never touches the laptop's disk, the Nix store or git. No .age file: nothing happens.
TS_KEY = secrets/tailscale-authkey.age
TS_USER_HOME = $(shell getent passwd $${SUDO_USER:-$$USER} | cut -d: -f6)
TS_MNT = /mnt/pi4-flash-firmware
pi4-tailscale-key:
	@if [ ! -f $(TS_KEY) ]; then echo "(no $(TS_KEY): on the Pi run 'sudo tailscale up --hostname=izels-pi4' once)"; exit 0; fi; \
	test -n "$(DEV)" || { echo "usage: sudo make pi4-tailscale-key DEV=/dev/sdX"; exit 1; }; \
	key=$$($(TS_USER_HOME)/.nix-profile/bin/rage -d -i $(TS_USER_HOME)/.ssh/nix-secrets $(TS_KEY)) || { echo "could not decrypt $(TS_KEY)"; exit 1; }; \
	p1=$$(lsblk -lnpo NAME $(DEV) | sed -n 2p); mp=$$(lsblk -no MOUNTPOINTS "$$p1" | head -1); own=""; \
	if [ -z "$$mp" ]; then mp=$(TS_MNT); mkdir -p "$$mp"; mount "$$p1" "$$mp" || exit 1; own=1; fi; \
	printf '%s\n' "$$key" > "$$mp/tailscale-authkey" && sync && \
	echo "Tailscale key on the card ($$p1): the Pi joins your tailnet as izels-pi4 on first boot, then deletes it"; \
	if [ -n "$$own" ]; then umount "$$mp"; fi

pi4-inspect:
	sfdisk -d $(PI4_IMG)
	dd if=$(PI4_IMG) bs=512 skip=16384 count=1048576 status=none > /tmp/pi4-fw.img
	MTOOLS_SKIP_CHECK=1 mtype -i /tmp/pi4-fw.img ::/extlinux/extlinux.conf | grep -v '^#'
	MTOOLS_SKIP_CHECK=1 mtype -i /tmp/pi4-fw.img ::/config.txt
	rm -f /tmp/pi4-fw.img

# From the Omnibook (any x86_64 NixOS with boot.binfmt.emulatedSystems = [ "aarch64-linux" ]):
# builds the Pi's exact system here (the same derivations as on the Pi, so cache.nixos.org's
# packages; only ours compile, under emulation), copies it over the fastest link (`izels-pi4`:
# sos-route), the Pi fetching cached packages itself (--use-substitutes), and switches it there
# (asks the Pi's sudo password once). `make pi4-deploy ACTION=boot`: from the next boot.
ACTION ?= switch
pi4-deploy:
	nixos-rebuild $(ACTION) --flake .#izels-pi4 --target-host izelnakri@izels-pi4 --use-substitutes --sudo --ask-sudo-password
# Was: a cross-compiled variant (izels-pi4-cross): none of its packages are cached, and it
# differs from what the Pi builds itself.
# 	nix run .#apps.nixinate.izels-pi4-cross

pi4-check: pi4-image
	nix run .#run-pi4 -- --static-only

# --ssh needs no image, so skip the build then.
run-pi4:
	$(if $(findstring --ssh,$(ARGS)),,nix build .#izels-pi4-image-ext4 -o result-izels-pi4-ext4 -L)
	nix run .#run-pi4 -- $(ARGS)

pi4-vm: pi4-image
	nix run .#run-pi4 -- --interactive $(ARGS)

# Feedback loop, fastest first (see hosts/izels-pi4/README.md "Testing"):
#   make pi4-test-fast  ~1-2 min cold, native KVM: unit tests + NixOS VMs (in parallel): the
#                       services, hotspot + sos-netd, boot menu, dashboard, Bluetooth access, *.izels-pi4
#                       names; on the Pi also the real host config (pi4-host). Same tests on both.
#   make pi4-verify     fast tier, the image you'll flash + its static checks (seconds), and its
#                       emulated boot (~15 min) only if the boot chain changed since the last one
#                       that passed (FULL=1: always). Before flashing.
#   make pi4-deploy && make run-pi4 ARGS="--ssh izels-pi4"   the real Pi, minutes.
# (checks.<system> in flake.nix: pi4Checks.)
PI4_ARM := $(filter aarch64 arm64,$(shell uname -m))
PI4_SYSTEM = $(if $(PI4_ARM),aarch64-linux,x86_64-linux)
# No VM, seconds each: the first thing to run while changing the menu or the boot tools.
PI4_QUICK_CHECKS = sos-menu fp6-boot sos-bt-keepalive sos-headset
PI4_FAST_CHECKS_x86_64-linux = $(PI4_QUICK_CHECKS) sos-rust bt-access sos-dashboard pi4-services sos-hotspot sos-netd pi4-boot-menu sos-usb-access sos-usb-tether sos-route sos-share sos-printing sos-sync sos-unlock tailnet-sites
# + the real host config on the Pi (natively a few minutes; on the laptop: make pi4-verify boots it)
PI4_FAST_CHECKS_aarch64-linux = $(PI4_FAST_CHECKS_x86_64-linux) pi4-host
PI4_FAST_CHECKS = $(PI4_FAST_CHECKS_$(PI4_SYSTEM))
# One test VM at a time on the Pi: they take 1-4 GB each, and all at once filled its 8 GB.
PI4_TEST_JOBS = $(if $(PI4_ARM),--max-jobs 1)
# ... and one test run at a time: a second `make pi4-test*` waits for the first (round 11: two at once
# loaded the Pi so a VM couldn't boot in the driver's 5 minutes).
PI4_TEST_LOCK = $(if $(PI4_ARM),flock $(HOME)/.cache/sos-tests.lock)
pi4-test-fast:
	$(PI4_TEST_LOCK) nix build $(foreach c,$(PI4_FAST_CHECKS),.#checks.$(PI4_SYSTEM).$(c)) --no-link -L --keep-going $(PI4_TEST_JOBS)

# Seconds, no VM (the menu, the Fairphone's boot tools, script tests): make pi4-test-quick
pi4-test-quick:
	nix build $(foreach c,$(PI4_QUICK_CHECKS),.#checks.$(PI4_SYSTEM).$(c)) --no-link -L --keep-going


# While working on one thing: only its tests (seconds-minutes); `make pi4-test-fast` before a switch.
#   make pi4-test T="sos-netd sos-hotspot"     names: nix eval .#checks.$(PI4_SYSTEM) --apply builtins.attrNames
#   make pi4-test-vm T=sos-netd                the test's VM(s) interactively: boots once, stays up;
#                                              in the Python prompt: start_all(), machine.succeed("..."),
#                                              test_script() runs the whole test. Ctrl-D quits.
pi4-test:
	@test -n "$(T)" || { echo 'usage: make pi4-test T="<check> [<check>...]"'; exit 2; }
	$(PI4_TEST_LOCK) nix build $(foreach c,$(T),.#checks.$(PI4_SYSTEM).$(c)) --no-link -L --keep-going $(PI4_TEST_JOBS)

# Only the checks this code hasn't passed yet (a check's result exists only once it passed, and
# changes with anything it depends on: exactly what a change affects), fastest first, stopping at
# the first failure. SKIP= to include the phone-kernel VM test (hours the first time).
pi4-test-changed:
	$(PI4_TEST_LOCK) scripts/sos-test-changed.sh $(PI4_SYSTEM)

# The Fairphone 6+ over its USB cable (it is 172.16.42.1 there; Tailscale: izels-fp6-plus).
#   make fp6-deploy     build its system here, copy it over, switch to it there (a rebuild writes its
#                       boot image to the running slot's boot partition: sos-fp6-install's checks)
#   make fp6-hwtest     sos-fp6-check on the phone: every part of its hardware, pass/FAIL/known
# Its password is sos.password (public, like the Pi's: modules/raspberry-pi/passwords.nix).
FP6 ?= izelnakri@172.16.42.1
FP6_PASSWORD ?= testing
FP6_SSH = nix shell nixpkgs\#sshpass -c sshpass -p '$(FP6_PASSWORD)' ssh -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$(HOME)/.cache/sos-fp6-known_hosts
# The system to build is the one the phone runs (its /etc/sos-fp6-root: ufs, sd; none: the
# first-install image), so a deploy never switches a system onto another root's disks.
# FP6_CONFIG=<nixosConfigurations name> overrides it.
fp6-deploy:
	root=$$($(FP6_SSH) $(FP6) 'cat /etc/sos-fp6-root 2>/dev/null || echo image') && \
	case "$$root" in ufs) cfg=fairphone-6-plus;; sd) cfg=fairphone-6-plus-sd;; image) cfg=fairphone-6-plus-image;; \
	  *) echo "the phone's root is '$$root'?" >&2; exit 1;; esac && cfg=$${FP6_CONFIG:-$$cfg} && \
	echo "the phone runs the $$root system: deploying $$cfg" && \
	sys=$$(nix build --no-link --print-out-paths --option extra-sandbox-paths /var/cache/ccache $(PI4_TEST_JOBS) \
	  .#nixosConfigurations.$$cfg.config.system.build.toplevel) && echo "system: $$sys" && \
	NIX_SSHOPTS="-o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$(HOME)/.cache/sos-fp6-known_hosts" \
	  nix shell nixpkgs\#sshpass -c sshpass -p '$(FP6_PASSWORD)' nix copy --to ssh://$(FP6) "$$sys" && \
	$(FP6_SSH) $(FP6) "echo '$(FP6_PASSWORD)' | sudo -S -p '' sh -c 'nix-env -p /nix/var/nix/profiles/system --set $$sys && $$sys/bin/switch-to-configuration switch'"
fp6-hwtest:
	$(FP6_SSH) $(FP6) "echo '$(FP6_PASSWORD)' | sudo -S -p '' sos-fp6-check"

# The phone stuck in a bootloader loop (START → logo → bootloader; slot a "unbootable"), round 13b:
# a boot image the bootloader can't start leaves it refusing even good ones, through power-offs,
# until stock Android's boot has run once. So: stock boot.img into boot_a, let it run (Android
# goes back to the bootloader by itself), then FP6_IMG (a NixOS boot image whose system is on the
# phone) into boot_a and start it. Only fastboot, only boot_a, the same slot (set_active a resets
# its retries; it never switches slots). The phone in its bootloader on the Pi's USB first.
FP6_STOCK_BOOT ?= $(HOME)/Backups/fairphone-6/stock/boot.img
FP6_IMG ?= $(HOME)/Backups/fairphone-6/nixos/card-system-boot.img
fp6-recover:
	@test "$$(head -c 8 '$(FP6_STOCK_BOOT)')" = "ANDROID!" || { echo "no stock boot.img at $(FP6_STOCK_BOOT)" >&2; exit 1; }
	@test "$$(head -c 8 '$(FP6_IMG)')" = "ANDROID!" || { echo "no NixOS boot image at $(FP6_IMG)" >&2; exit 1; }
	@fastboot devices | grep -q fastboot || { echo "the phone isn't in its bootloader on USB" >&2; exit 1; }
	@[ "$$(fastboot getvar current-slot 2>&1 | head -1)" = "current-slot: a" ] || { echo "not slot a: not touching it" >&2; exit 1; }
	fastboot flash boot_a '$(FP6_STOCK_BOOT)' && fastboot set_active a && fastboot reboot
	@echo "stock Android's boot running; waiting for the bootloader again..."; sleep 15
	@for i in $$(seq 60); do fastboot devices | grep -q fastboot && break; sleep 3; done; fastboot devices | grep -q fastboot
	fastboot flash boot_a '$(FP6_IMG)' && fastboot set_active a && fastboot reboot
	@echo "NixOS starting (then: make fp6-hwtest)"

pi4-test-vm:
	@test -n "$(T)" || { echo 'usage: make pi4-test-vm T=<check>'; exit 2; }
	nix run .#checks.$(PI4_SYSTEM).$(T).driverInteractive
pi4-verify: pi4-test-fast
	nix build .#izels-pi4-image-full -o result-izels-pi4-full -L
	@# The image's intermediate root filesystem (~3-6 GB) is garbage once the image exists: free it
	@# (nix-store --delete refuses anything still referenced), or repeated runs fill the disk.
	@for fs in /nix/store/*-btrfs-fs.img-*; do [ -e "$$fs" ] && [ -z "$$(nix-store -q --roots "$$fs")" ] && \
	  nix-store --delete "$$fs" >/dev/null 2>&1 && echo "freed $$fs"; done; true
	@# (no suspend mid-run: a sleeping laptop stalls the emulated boot and trips the timeouts)
	systemd-inhibit --what=sleep:idle --why="make pi4-verify" \
	  nix run .#run-pi4 -- --keep-going $(if $(FULL),,--boot-if-changed) $(ARGS) "$$(ls result-izels-pi4-full/sd-image/*.img)"

.PHONY: fp6-recover pi4-test-quick pi4-encrypt pi4-encrypt-update pi4-image pi4-image-btrfs pi4-image-btrfs-full pi4-flash pi4-tailscale-key pi4-inspect pi4-deploy pi4-check run-pi4 pi4-vm pi4-test-fast pi4-test pi4-test-vm pi4-verify
