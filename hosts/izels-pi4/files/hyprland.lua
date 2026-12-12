-- Hyprland 0.57.2: izels-pi4 port of static/.config/hypr/hyprland.lua (the config the laptop
-- runs without errors). Installed as /etc/hypr/hyprland.lua and started via
-- `start-hyprland -- --config ...` from the tty1 login; ~/.config/hypr/hyprland.lua wins if
-- it exists. Changes for the Pi are marked "pi4:".

-- pi4: any output (HDMI, DisplayLink) at its preferred mode, the scale from its size and
-- resolution ("auto": a 24" 1080p screen 1, a 4K one about 2, so text keeps its size on a HiDPI
-- screen). Laptop: eDP-1, highres, scale 2. (Was: scale = 1, tiny on a HiDPI screen.)
hl.monitor({
	output = "",
	mode = "preferred",
	position = "auto",
	scale = "auto",
})

hl.config({
	general = {
		gaps_in = 0,
		gaps_out = 0,
		border_size = 0,
	},

	debug = {
		disable_logs = false,
		vfr = true,
	},

	decoration = {
		blur = {
			enabled = false,
		},
		inactive_opacity = 0.80,
	},

	-- pi4: animations off; the V3D GPU is modest
	animations = {
		enabled = false,
	},

	input = {
		-- Keys: repeat after 200 ms held (a normal press is ~100 ms, so never doubled), then 50/s.
		repeat_delay = 200,
		repeat_rate = 50,
		-- Mouse: the fastest (-1.0..1.0), every device.
		sensitivity = 1.0,
		natural_scroll = true,
		-- Wheel: 1.5x the lines per notch (round 11: scrolling felt slow), in every app.
		scroll_factor = 1.5,

		touchpad = {
			natural_scroll = true,
			-- Two-finger scroll: 2x (a touchpad sends many small steps; 1.0 crawled).
			scroll_factor = 2.0,
		},
	},

	misc = {
		disable_hyprland_logo = true,
		-- pi4: if hyprlock ever crashes, `sos-relock` (over SSH) can lock again instead of the
		-- session staying on Hyprland's "lockscreen died" screen
		allow_session_lock_restore = true,
	},

	ecosystem = {
		no_update_news = true,
		no_donation_nag = true,
	},

	xwayland = {
		force_zero_scaling = true,
	},
})

-- pi4: no GDK_SCALE=2 (laptop HiDPI only)
-- hl.env("GDK_SCALE", "2")
hl.env("XCURSOR_SIZE", "24")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")
-- pi4: Chromium/Electron apps (Brave...) native on Wayland (nixpkgs' wrappers read this): they
-- follow each screen's scale, sharp; under XWayland (force_zero_scaling above) they'd be tiny on
-- a HiDPI screen, or blurry if scaled. GTK and Qt apps on Wayland follow it by themselves.
hl.env("NIXOS_OZONE_WL", "1")

local mainMod = "SUPER"

-- Applications
-- pi4: alacritty, as on the omnibook (it opens herdr: home/pi4.nix); was foot. dolphin/wofi not in the image yet
hl.bind("SUPER + Q", hl.dsp.exec_cmd("alacritty"))
hl.bind("SUPER + SHIFT + Q", hl.dsp.exec_cmd("alacritty"))
hl.bind("SUPER + RETURN", hl.dsp.exec_cmd("alacritty"))
hl.bind("CTRL + ALT + T", hl.dsp.exec_cmd("alacritty")) -- the common one, for keyboards with an odd SUPER key
hl.bind("SUPER + R", hl.dsp.exec_cmd("alacritty -e nmtui"))
-- pi4: accept the Bluetooth pairing request the Pi shows ("Pair <phone>? <code>"); also on the
-- lock screen (locked), so pairing a phone never needs the password first
hl.bind("SUPER + Y", hl.dsp.exec_cmd("bt-accept"), { locked = true })
-- Notifications (mako): hide the newest / bring back the last hidden one
hl.bind("SUPER + N", hl.dsp.exec_cmd("makoctl dismiss"))
hl.bind("SUPER + SHIFT + N", hl.dsp.exec_cmd("makoctl restore"))
-- pi4: VITURE glasses head tracking (XRLinuxDriver): head moves the mouse / off
hl.bind("SUPER + G", hl.dsp.exec_cmd("xr-glasses mouse"))
hl.bind("SUPER + SHIFT + G", hl.dsp.exec_cmd("xr-glasses off"))
-- hl.bind("SUPER + Q", hl.dsp.exec_cmd("alacritty"))
-- hl.bind("SUPER + SHIFT + Q", hl.dsp.exec_cmd("ghostty"))
-- hl.bind("SUPER + E", hl.dsp.exec_cmd("dolphin"))
-- hl.bind("SUPER + R", hl.dsp.exec_cmd("wofi --show drun"))

-- Window management
hl.bind("SUPER + C", hl.dsp.window.close())
hl.bind("SUPER + V", hl.dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + P", hl.dsp.window.pseudo())
hl.bind("SUPER + J", hl.dsp.layout("togglesplit"))

-- Exit Hyprland
hl.bind("SUPER + M", hl.dsp.exit())

-- Focus movement
hl.bind("SUPER + LEFT", hl.dsp.focus({ direction = "l" }))
hl.bind("SUPER + RIGHT", hl.dsp.focus({ direction = "r" }))
hl.bind("SUPER + UP", hl.dsp.focus({ direction = "u" }))
hl.bind("SUPER + DOWN", hl.dsp.focus({ direction = "d" }))

-- Workspace navigation
hl.bind("SUPER + H", hl.dsp.focus({ workspace = "e-1" }))
hl.bind("SUPER + L", hl.dsp.focus({ workspace = "e+1" }))

-- Workspace switching and window movement
for i = 1, 10 do
	local key = tostring(i % 10)

	hl.bind("SUPER + " .. key, hl.dsp.focus({ workspace = i }))

	hl.bind("SUPER + SHIFT + " .. key, hl.dsp.window.move({ workspace = i }))
end

-- Scroll through workspaces
hl.bind("SUPER + mouse_down", hl.dsp.focus({ workspace = "e+1" }))
hl.bind("SUPER + mouse_up", hl.dsp.focus({ workspace = "e-1" }))

-- Mouse window movement and resizing
hl.bind("SUPER + mouse:272", hl.dsp.window.drag())
hl.bind("SUPER + mouse:273", hl.dsp.window.resize())

-- pi4: volumectl/lightctl (laptop media keys) aren't on the Pi; no backlight on HDMI
-- hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("volumectl -u up"))
-- hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("volumectl -u down"))
-- hl.bind("XF86AudioMute", hl.dsp.exec_cmd("volumectl toggle-mute"))
-- hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd("volumectl -m toggle-mute"))
-- hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd("lightctl up"))
-- hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd("lightctl down"))

-- Startup
hl.on("hyprland.start", function()
	-- pi4: `sd` and start.sh (awww, nm-applet) aren't in the image yet; mako and ironbar start below
	-- hl.exec_cmd("sd activation systemd-reset-services && timedatectl set-ntp true")
	-- hl.exec_cmd("bash ~/.config/hypr/start.sh")

	-- The top bar (home/ironbar.nix) runs as a user service, so it needs the session's variables
	-- first (Hyprland's for the workspaces/title widgets); restart, as start.sh does on the omnibook.
	hl.exec_cmd(
		"dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP HYPRLAND_INSTANCE_SIGNATURE"
			.. " && systemctl --user restart ironbar.service"
	)
	-- Notifications (home/notifications.nix, as start.sh does on the omnibook)
	hl.exec_cmd("mako")
	-- pi4: virtual output when no monitor is connected, then lock (sos.desktop.alwaysOn: the
	-- session starts at boot by autologin, so it must start locked)
	hl.exec_cmd("command -v sos-session-start >/dev/null && sos-session-start")
	-- pi4: XR glasses plug-and-play on any output (sos.xrGlasses: modules/raspberry-pi/xr-glasses.nix)
	hl.exec_cmd("command -v sos-display-watch >/dev/null && sos-display-watch")
	-- Each screen's mode within what this machine draws smoothly (modules/sos-display.nix), then on
	-- every plug. (The rule at the top stays the default until it runs.)
	hl.exec_cmd("command -v sos-display-modes >/dev/null && sos-display-modes")
	hl.exec_cmd("alacritty") -- a terminal (herdr) ready behind the lock screen
end)
