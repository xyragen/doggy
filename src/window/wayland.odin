// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Native Wayland window backend: wl_display connection, xdg shell toplevel,
// EGL OpenGL 3.3 context over wl_egl_window, xkbcommon key translation,
// pointer and wheel input, CLIPBOARD through wl_data_device, PRIMARY through
// zwp_primary_selection_device_manager_v1, decorations through
// zxdg_decoration_manager_v1, and text input through
// zwp_text_input_manager_v3 (text input unstable v3).
//
// Requests are sent with wl_proxy_marshal_flags because all generated Wayland
// client request helpers are static inline C functions. Core interface tables
// come from libwayland-client; the xdg shell and text input tables are
// defined below from the protocol XML. Events are decoded by libwayland and
// delivered to the listener tables stored in Wayland_Window.

package window

import "core:strings"
import "core:time"
import sys "../sys"
import gl "vendor:OpenGL"
import egl "vendor:egl"

// ------------------------------------------------------------ Wayland ABI

Wl_Interface :: struct {
	name:         cstring,
	version:      i32,
	method_count: i32,
	methods:      rawptr,
	event_count:  i32,
	events:       rawptr,
}

Wl_Message :: struct {
	name:      cstring,
	signature: cstring,
	types:     rawptr,
}

Wl_Array :: struct {
	size:  uint,
	alloc: uint,
	data:  rawptr,
}

foreign import wayland_client "system:wayland-client"
@(default_calling_convention = "c")
foreign wayland_client {
	wl_display_connect :: proc(name: cstring) -> rawptr ---
	wl_display_disconnect :: proc(display: rawptr) ---
	wl_display_roundtrip :: proc(display: rawptr) -> i32 ---
	wl_display_flush :: proc(display: rawptr) -> i32 ---
	wl_display_dispatch_pending :: proc(display: rawptr) -> i32 ---
	wl_display_prepare_read :: proc(display: rawptr) -> i32 ---
	wl_display_read_events :: proc(display: rawptr) -> i32 ---
	wl_display_cancel_read :: proc(display: rawptr) ---
	wl_display_get_fd :: proc(display: rawptr) -> i32 ---
	wl_proxy_marshal_flags :: proc(proxy: rawptr, opcode: u32, iface: rawptr, version: u32, flags: u32, #c_vararg args: ..any) -> rawptr ---
	wl_proxy_add_listener :: proc(proxy: rawptr, implementation: rawptr, data: rawptr) -> i32 ---
	wl_proxy_get_version :: proc(proxy: rawptr) -> u32 ---
	wl_proxy_destroy :: proc(proxy: rawptr) ---

	wl_registry_interface: Wl_Interface
	wl_compositor_interface: Wl_Interface
	wl_surface_interface: Wl_Interface
	wl_seat_interface: Wl_Interface
	wl_pointer_interface: Wl_Interface
	wl_keyboard_interface: Wl_Interface
	wl_shm_interface: Wl_Interface
	wl_data_device_manager_interface: Wl_Interface
	wl_data_device_interface: Wl_Interface
	wl_data_source_interface: Wl_Interface
	wl_data_offer_interface: Wl_Interface
	wl_output_interface: Wl_Interface
}

foreign import wayland_egl "system:wayland-egl"
@(default_calling_convention = "c")
foreign wayland_egl {
	wl_egl_window_create :: proc(surface: rawptr, width, height: i32) -> rawptr ---
	wl_egl_window_destroy :: proc(window: rawptr) ---
	wl_egl_window_resize :: proc(window: rawptr, width, height, dx, dy: i32) ---
}

Wl_Cursor_Image :: struct {
	width:     u32,
	height:    u32,
	hotspot_x: u32,
	hotspot_y: u32,
	delay:     u32,
}

Wl_Cursor :: struct {
	image_count: u32,
	images:      [^]^Wl_Cursor_Image,
	name:        cstring,
}

foreign import wayland_cursor "system:wayland-cursor"
@(default_calling_convention = "c")
foreign wayland_cursor {
	wl_cursor_theme_load :: proc(name: cstring, size: i32, shm: rawptr) -> rawptr ---
	wl_cursor_theme_destroy :: proc(theme: rawptr) ---
	wl_cursor_theme_get_cursor :: proc(theme: rawptr, name: cstring) -> ^Wl_Cursor ---
	wl_cursor_image_get_buffer :: proc(image: ^Wl_Cursor_Image) -> rawptr ---
}

// ------------------------------------------------------------ xkbcommon

foreign import xkbcommon "system:xkbcommon"
@(default_calling_convention = "c")
foreign xkbcommon {
	xkb_context_new :: proc(flags: u32) -> rawptr ---
	xkb_context_unref :: proc(ctx: rawptr) ---
	xkb_keymap_new_from_string :: proc(ctx: rawptr, text: cstring, format: u32, flags: u32) -> rawptr ---
	xkb_keymap_unref :: proc(keymap: rawptr) ---
	xkb_state_new :: proc(keymap: rawptr) -> rawptr ---
	xkb_state_unref :: proc(state: rawptr) ---
	xkb_state_update_mask :: proc(state: rawptr, depressed, latched, locked, depressed_layout, latched_layout, locked_layout: u32) -> u32 ---
	xkb_state_update_key :: proc(state: rawptr, key: u32, direction: u32) -> u32 ---
	xkb_state_key_get_one_sym :: proc(state: rawptr, key: u32) -> u32 ---
	xkb_state_key_get_utf8 :: proc(state: rawptr, key: u32, buffer: [^]u8, size: uint) -> i32 ---
	xkb_state_mod_name_is_active :: proc(state: rawptr, name: cstring, kind: u32) -> i32 ---
	xkb_state_key_get_layout :: proc(state: rawptr, key: u32) -> u32 ---
	xkb_keymap_key_get_syms_by_level :: proc(keymap: rawptr, key: u32, layout: u32, level: u32, syms_out: ^rawptr) -> i32 ---
	xkb_keysym_to_utf32 :: proc(keysym: u32) -> u32 ---
}

XKB_KEYMAP_FORMAT_TEXT_V1 :: u32(1)
XKB_STATE_MODS_EFFECTIVE :: u32(1 << 3)
XKB_KEY_UP   :: u32(0)
XKB_KEY_DOWN :: u32(1)

// ------------------------------------------------------------ protocol tables

@(private = "file")
xdg_positioner_interface: Wl_Interface = Wl_Interface{"xdg_positioner", 7, 0, nil, 0, nil}

@(private = "file")
xdg_popup_interface: Wl_Interface = Wl_Interface{"xdg_popup", 7, 0, nil, 0, nil}

@(private = "file")
xdg_toplevel_seat_types := [1]^Wl_Interface{&wl_seat_interface}

@(private = "file")
xdg_toplevel_fullscreen_types := [1]^Wl_Interface{&wl_output_interface}

@(private = "file")
xdg_toplevel_requests := [14]Wl_Message{
	{"destroy", "", nil},
	{"set_parent", "?o", nil},
	{"set_title", "s", nil},
	{"set_app_id", "s", nil},
	{"show_window_menu", "ouii", rawptr(&xdg_toplevel_seat_types[0])},
	{"move", "ou", rawptr(&xdg_toplevel_seat_types[0])},
	{"resize", "ouu", rawptr(&xdg_toplevel_seat_types[0])},
	{"set_max_size", "ii", nil},
	{"set_min_size", "ii", nil},
	{"set_maximized", "", nil},
	{"unset_maximized", "", nil},
	{"set_fullscreen", "?o", rawptr(&xdg_toplevel_fullscreen_types[0])},
	{"unset_fullscreen", "", nil},
	{"set_minimized", "", nil},
}

@(private = "file")
xdg_toplevel_events := [4]Wl_Message{
	{"configure", "iia", nil},
	{"close", "", nil},
	{"configure_bounds", "4ii", nil},
	{"wm_capabilities", "5a", nil},
}

@(private = "file")
xdg_toplevel_interface: Wl_Interface = Wl_Interface{
	"xdg_toplevel", 7,
	14, rawptr(&xdg_toplevel_requests[0]),
	4, rawptr(&xdg_toplevel_events[0]),
}

@(private = "file")
xdg_surface_get_toplevel_types := [1]^Wl_Interface{&xdg_toplevel_interface}

@(private = "file")
xdg_surface_requests := [5]Wl_Message{
	{"destroy", "", nil},
	{"get_toplevel", "n", rawptr(&xdg_surface_get_toplevel_types[0])},
	{"get_popup", "n?oo", nil},
	{"set_window_geometry", "iiii", nil},
	{"ack_configure", "u", nil},
}

@(private = "file")
xdg_surface_events := [1]Wl_Message{
	{"configure", "u", nil},
}

@(private = "file")
xdg_surface_interface: Wl_Interface = Wl_Interface{
	"xdg_surface", 7,
	5, rawptr(&xdg_surface_requests[0]),
	1, rawptr(&xdg_surface_events[0]),
}

@(private = "file")
xdg_wm_base_get_xdg_surface_types := [2]^Wl_Interface{&xdg_surface_interface, &wl_surface_interface}

@(private = "file")
xdg_wm_base_requests := [4]Wl_Message{
	{"destroy", "", nil},
	{"create_positioner", "n", nil},
	{"get_xdg_surface", "no", rawptr(&xdg_wm_base_get_xdg_surface_types[0])},
	{"pong", "u", nil},
}

@(private = "file")
xdg_wm_base_events := [1]Wl_Message{
	{"ping", "u", nil},
}

@(private = "file")
xdg_wm_base_interface: Wl_Interface = Wl_Interface{
	"xdg_wm_base", 7,
	4, rawptr(&xdg_wm_base_requests[0]),
	1, rawptr(&xdg_wm_base_events[0]),
}

@(private = "file")
text_input_requests := [11]Wl_Message{
	{"destroy", "", nil},
	{"enable", "", nil},
	{"disable", "", nil},
	{"set_surrounding_text", "sii", nil},
	{"set_text_change_cause", "u", nil},
	{"set_content_type", "uu", nil},
	{"set_cursor_rectangle", "iiii", nil},
	{"commit", "", nil},
	{"set_available_actions", "2a", nil},
	{"show_input_panel", "2", nil},
	{"hide_input_panel", "2", nil},
}

@(private = "file")
text_input_surface_types := [1]^Wl_Interface{&wl_surface_interface}

@(private = "file")
text_input_events := [9]Wl_Message{
	{"enter", "o", rawptr(&text_input_surface_types[0])},
	{"leave", "o", rawptr(&text_input_surface_types[0])},
	{"preedit_string", "?sii", nil},
	{"commit_string", "?s", nil},
	{"delete_surrounding_text", "uu", nil},
	{"done", "u", nil},
	{"action", "2uu", nil},
	{"language", "2s", nil},
	{"preedit_hint", "2uuu", nil},
}

@(private = "file")
zwp_text_input_v3_interface: Wl_Interface = Wl_Interface{
	"zwp_text_input_v3", 2,
	11, rawptr(&text_input_requests[0]),
	9, rawptr(&text_input_events[0]),
}

@(private = "file")
text_input_manager_get_types := [2]^Wl_Interface{&zwp_text_input_v3_interface, &wl_seat_interface}

@(private = "file")
text_input_manager_requests := [2]Wl_Message{
	{"destroy", "", nil},
	{"get_text_input", "no", rawptr(&text_input_manager_get_types[0])},
}

@(private = "file")
zwp_text_input_manager_v3_interface: Wl_Interface = Wl_Interface{
	"zwp_text_input_manager_v3", 2,
	2, rawptr(&text_input_manager_requests[0]),
	0, nil,
}

@(private = "file")
primary_offer_requests := [2]Wl_Message{
	{"receive", "sh", nil},
	{"destroy", "", nil},
}

@(private = "file")
primary_offer_events := [1]Wl_Message{
	{"offer", "s", nil},
}

@(private = "file")
zwp_primary_selection_offer_v1_interface: Wl_Interface = Wl_Interface{
	"zwp_primary_selection_offer_v1", 1,
	2, rawptr(&primary_offer_requests[0]),
	1, rawptr(&primary_offer_events[0]),
}

@(private = "file")
primary_source_requests := [2]Wl_Message{
	{"offer", "s", nil},
	{"destroy", "", nil},
}

@(private = "file")
primary_source_events := [2]Wl_Message{
	{"send", "sh", nil},
	{"cancelled", "", nil},
}

@(private = "file")
zwp_primary_selection_source_v1_interface: Wl_Interface = Wl_Interface{
	"zwp_primary_selection_source_v1", 1,
	2, rawptr(&primary_source_requests[0]),
	2, rawptr(&primary_source_events[0]),
}

@(private = "file")
primary_device_set_selection_types := [2]^Wl_Interface{&zwp_primary_selection_source_v1_interface, nil}

@(private = "file")
primary_device_requests := [2]Wl_Message{
	{"set_selection", "?ou", rawptr(&primary_device_set_selection_types[0])},
	{"destroy", "", nil},
}

@(private = "file")
primary_device_offer_types := [1]^Wl_Interface{&zwp_primary_selection_offer_v1_interface}

@(private = "file")
primary_device_events := [2]Wl_Message{
	{"data_offer", "n", rawptr(&primary_device_offer_types[0])},
	{"selection", "?o", rawptr(&primary_device_offer_types[0])},
}

@(private = "file")
zwp_primary_selection_device_v1_interface: Wl_Interface = Wl_Interface{
	"zwp_primary_selection_device_v1", 1,
	2, rawptr(&primary_device_requests[0]),
	2, rawptr(&primary_device_events[0]),
}

@(private = "file")
primary_manager_create_source_types := [1]^Wl_Interface{&zwp_primary_selection_source_v1_interface}

@(private = "file")
primary_manager_get_device_types := [2]^Wl_Interface{&zwp_primary_selection_device_v1_interface, &wl_seat_interface}

@(private = "file")
primary_manager_requests := [3]Wl_Message{
	{"create_source", "n", rawptr(&primary_manager_create_source_types[0])},
	{"get_device", "no", rawptr(&primary_manager_get_device_types[0])},
	{"destroy", "", nil},
}

@(private = "file")
zwp_primary_selection_device_manager_v1_interface: Wl_Interface = Wl_Interface{
	"zwp_primary_selection_device_manager_v1", 1,
	3, rawptr(&primary_manager_requests[0]),
	0, nil,
}

@(private = "file")
decoration_requests := [3]Wl_Message{
	{"destroy", "", nil},
	{"set_mode", "u", nil},
	{"unset_mode", "", nil},
}

@(private = "file")
decoration_events := [1]Wl_Message{
	{"configure", "u", nil},
}

@(private = "file")
zxdg_toplevel_decoration_v1_interface: Wl_Interface = Wl_Interface{
	"zxdg_toplevel_decoration_v1", 2,
	3, rawptr(&decoration_requests[0]),
	1, rawptr(&decoration_events[0]),
}

@(private = "file")
decoration_manager_get_decoration_types := [2]^Wl_Interface{&zxdg_toplevel_decoration_v1_interface, &xdg_toplevel_interface}

@(private = "file")
decoration_manager_requests := [2]Wl_Message{
	{"destroy", "", nil},
	{"get_toplevel_decoration", "no", rawptr(&decoration_manager_get_decoration_types[0])},
}

@(private = "file")
zxdg_decoration_manager_v1_interface: Wl_Interface = Wl_Interface{
	"zxdg_decoration_manager_v1", 2,
	2, rawptr(&decoration_manager_requests[0]),
	0, nil,
}

// ------------------------------------------------------------ requests

WL_MARSHAL_FLAG_DESTROY :: u32(1)

@(private = "file")
wl_display_get_registry :: proc "contextless" (dpy: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(dpy, 1, &wl_registry_interface, 1, 0, nil)
}

@(private = "file")
wl_registry_bind :: proc "contextless" (reg: rawptr, name: u32, iface: ^Wl_Interface, iface_name: cstring, version: u32) -> rawptr {
	return wl_proxy_marshal_flags(reg, 0, iface, version, 0, name, iface_name, version, nil)
}

@(private = "file")
wl_compositor_create_surface :: proc "contextless" (comp: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(comp, 0, &wl_surface_interface, wl_proxy_get_version(comp), 0, nil)
}

@(private = "file")
wl_surface_commit :: proc "contextless" (surface: rawptr) {
	wl_proxy_marshal_flags(surface, 6, nil, wl_proxy_get_version(surface), 0)
}

@(private = "file")
wl_surface_attach :: proc "contextless" (surface: rawptr, buffer: rawptr, x, y: i32) {
	wl_proxy_marshal_flags(surface, 1, nil, wl_proxy_get_version(surface), 0, buffer, x, y)
}

@(private = "file")
wl_surface_damage :: proc "contextless" (surface: rawptr, x, y, width, height: i32) {
	wl_proxy_marshal_flags(surface, 2, nil, wl_proxy_get_version(surface), 0, x, y, width, height)
}

@(private = "file")
wl_surface_destroy :: proc "contextless" (surface: rawptr) {
	wl_proxy_marshal_flags(surface, 0, nil, wl_proxy_get_version(surface), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
wl_seat_get_pointer :: proc "contextless" (seat: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(seat, 0, &wl_pointer_interface, wl_proxy_get_version(seat), 0, nil)
}

@(private = "file")
wl_seat_get_keyboard :: proc "contextless" (seat: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(seat, 1, &wl_keyboard_interface, wl_proxy_get_version(seat), 0, nil)
}

@(private = "file")
wl_pointer_set_cursor :: proc "contextless" (pointer: rawptr, serial: u32, surface: rawptr, hotspot_x, hotspot_y: i32) {
	wl_proxy_marshal_flags(pointer, 0, nil, wl_proxy_get_version(pointer), 0, serial, surface, hotspot_x, hotspot_y)
}

@(private = "file")
wl_pointer_release :: proc "contextless" (pointer: rawptr) {
	wl_proxy_marshal_flags(pointer, 1, nil, wl_proxy_get_version(pointer), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
wl_keyboard_release :: proc "contextless" (kb: rawptr) {
	wl_proxy_marshal_flags(kb, 0, nil, wl_proxy_get_version(kb), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
wl_data_device_manager_create_data_source :: proc "contextless" (mgr: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(mgr, 0, &wl_data_source_interface, wl_proxy_get_version(mgr), 0, nil)
}

@(private = "file")
wl_data_device_manager_get_data_device :: proc "contextless" (mgr: rawptr, seat: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(mgr, 1, &wl_data_device_interface, wl_proxy_get_version(mgr), 0, nil, seat)
}

@(private = "file")
wl_data_source_offer :: proc "contextless" (source: rawptr, mime: cstring) {
	wl_proxy_marshal_flags(source, 0, nil, wl_proxy_get_version(source), 0, mime)
}

@(private = "file")
wl_data_source_destroy :: proc "contextless" (source: rawptr) {
	wl_proxy_marshal_flags(source, 1, nil, wl_proxy_get_version(source), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
wl_data_device_set_selection :: proc "contextless" (dev: rawptr, source: rawptr, serial: u32) {
	wl_proxy_marshal_flags(dev, 1, nil, wl_proxy_get_version(dev), 0, source, serial)
}

@(private = "file")
wl_data_offer_receive :: proc "contextless" (offer: rawptr, mime: cstring, fd: i32) {
	wl_proxy_marshal_flags(offer, 1, nil, wl_proxy_get_version(offer), 0, mime, fd)
}

@(private = "file")
wl_data_offer_destroy :: proc "contextless" (offer: rawptr) {
	wl_proxy_marshal_flags(offer, 2, nil, wl_proxy_get_version(offer), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
wl_primary_selection_manager_create_source :: proc "contextless" (mgr: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(mgr, 0, &zwp_primary_selection_source_v1_interface, wl_proxy_get_version(mgr), 0, nil)
}

@(private = "file")
wl_primary_selection_manager_get_device :: proc "contextless" (mgr: rawptr, seat: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(mgr, 1, &zwp_primary_selection_device_v1_interface, wl_proxy_get_version(mgr), 0, nil, seat)
}

@(private = "file")
wl_primary_selection_device_set_selection :: proc "contextless" (dev: rawptr, source: rawptr, serial: u32) {
	wl_proxy_marshal_flags(dev, 0, nil, wl_proxy_get_version(dev), 0, source, serial)
}

@(private = "file")
wl_primary_selection_offer_receive :: proc "contextless" (offer: rawptr, mime: cstring, fd: i32) {
	wl_proxy_marshal_flags(offer, 0, nil, wl_proxy_get_version(offer), 0, mime, fd)
}

@(private = "file")
wl_primary_selection_offer_destroy :: proc "contextless" (offer: rawptr) {
	wl_proxy_marshal_flags(offer, 1, nil, wl_proxy_get_version(offer), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
wl_primary_selection_source_offer :: proc "contextless" (source: rawptr, mime: cstring) {
	wl_proxy_marshal_flags(source, 0, nil, wl_proxy_get_version(source), 0, mime)
}

@(private = "file")
wl_primary_selection_source_destroy :: proc "contextless" (source: rawptr) {
	wl_proxy_marshal_flags(source, 1, nil, wl_proxy_get_version(source), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
zxdg_decoration_manager_get_toplevel_decoration :: proc "contextless" (mgr: rawptr, toplevel: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(mgr, 1, &zxdg_toplevel_decoration_v1_interface, wl_proxy_get_version(mgr), 0, nil, toplevel)
}

@(private = "file")
zxdg_toplevel_decoration_set_mode :: proc "contextless" (deco: rawptr, mode: u32) {
	wl_proxy_marshal_flags(deco, 1, nil, wl_proxy_get_version(deco), 0, mode)
}

@(private = "file")
zxdg_toplevel_decoration_destroy :: proc "contextless" (deco: rawptr) {
	wl_proxy_marshal_flags(deco, 0, nil, wl_proxy_get_version(deco), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
xdg_toplevel_set_max_size :: proc "contextless" (toplevel: rawptr, width, height: i32) {
	wl_proxy_marshal_flags(toplevel, 7, nil, wl_proxy_get_version(toplevel), 0, width, height)
}

@(private = "file")
xdg_toplevel_set_maximized :: proc "contextless" (toplevel: rawptr) {
	wl_proxy_marshal_flags(toplevel, 9, nil, wl_proxy_get_version(toplevel), 0)
}

@(private = "file")
xdg_toplevel_unset_maximized :: proc "contextless" (toplevel: rawptr) {
	wl_proxy_marshal_flags(toplevel, 10, nil, wl_proxy_get_version(toplevel), 0)
}

@(private = "file")
xdg_toplevel_set_fullscreen :: proc "contextless" (toplevel: rawptr) {
	wl_proxy_marshal_flags(toplevel, 11, nil, wl_proxy_get_version(toplevel), 0, nil)
}

@(private = "file")
xdg_toplevel_unset_fullscreen :: proc "contextless" (toplevel: rawptr) {
	wl_proxy_marshal_flags(toplevel, 12, nil, wl_proxy_get_version(toplevel), 0)
}

@(private = "file")
xdg_toplevel_set_minimized :: proc "contextless" (toplevel: rawptr) {
	wl_proxy_marshal_flags(toplevel, 13, nil, wl_proxy_get_version(toplevel), 0)
}

@(private = "file")
xdg_toplevel_move :: proc "contextless" (toplevel: rawptr, seat: rawptr, serial: u32) {
	wl_proxy_marshal_flags(toplevel, 5, nil, wl_proxy_get_version(toplevel), 0, seat, serial)
}

@(private = "file")
xdg_toplevel_resize :: proc "contextless" (toplevel: rawptr, seat: rawptr, serial: u32, edges: u32) {
	wl_proxy_marshal_flags(toplevel, 6, nil, wl_proxy_get_version(toplevel), 0, seat, serial, edges)
}

@(private = "file")
xdg_wm_base_get_xdg_surface :: proc "contextless" (wm: rawptr, surface: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(wm, 2, &xdg_surface_interface, wl_proxy_get_version(wm), 0, nil, surface)
}

@(private = "file")
xdg_wm_base_pong :: proc "contextless" (wm: rawptr, serial: u32) {
	wl_proxy_marshal_flags(wm, 3, nil, wl_proxy_get_version(wm), 0, serial)
}

@(private = "file")
xdg_surface_get_toplevel :: proc "contextless" (surface: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(surface, 1, &xdg_toplevel_interface, wl_proxy_get_version(surface), 0, nil)
}

@(private = "file")
xdg_surface_ack_configure :: proc "contextless" (surface: rawptr, serial: u32) {
	wl_proxy_marshal_flags(surface, 4, nil, wl_proxy_get_version(surface), 0, serial)
}

@(private = "file")
xdg_surface_destroy :: proc "contextless" (surface: rawptr) {
	wl_proxy_marshal_flags(surface, 0, nil, wl_proxy_get_version(surface), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
xdg_toplevel_set_title :: proc "contextless" (toplevel: rawptr, title: cstring) {
	wl_proxy_marshal_flags(toplevel, 2, nil, wl_proxy_get_version(toplevel), 0, title)
}

@(private = "file")
xdg_toplevel_set_app_id :: proc "contextless" (toplevel: rawptr, app_id: cstring) {
	wl_proxy_marshal_flags(toplevel, 3, nil, wl_proxy_get_version(toplevel), 0, app_id)
}

@(private = "file")
xdg_toplevel_set_min_size :: proc "contextless" (toplevel: rawptr, width, height: i32) {
	wl_proxy_marshal_flags(toplevel, 8, nil, wl_proxy_get_version(toplevel), 0, width, height)
}

@(private = "file")
xdg_toplevel_destroy :: proc "contextless" (toplevel: rawptr) {
	wl_proxy_marshal_flags(toplevel, 0, nil, wl_proxy_get_version(toplevel), WL_MARSHAL_FLAG_DESTROY)
}

@(private = "file")
zwp_text_input_manager_v3_get_text_input :: proc "contextless" (mgr: rawptr, seat: rawptr) -> rawptr {
	return wl_proxy_marshal_flags(mgr, 1, &zwp_text_input_v3_interface, wl_proxy_get_version(mgr), 0, nil, seat)
}

@(private = "file")
zwp_text_input_v3_enable :: proc "contextless" (ti: rawptr) {
	wl_proxy_marshal_flags(ti, 1, nil, wl_proxy_get_version(ti), 0)
}

@(private = "file")
zwp_text_input_v3_disable :: proc "contextless" (ti: rawptr) {
	wl_proxy_marshal_flags(ti, 2, nil, wl_proxy_get_version(ti), 0)
}

@(private = "file")
zwp_text_input_v3_set_cursor_rectangle :: proc "contextless" (ti: rawptr, x, y, width, height: i32) {
	wl_proxy_marshal_flags(ti, 6, nil, wl_proxy_get_version(ti), 0, x, y, width, height)
}

@(private = "file")
zwp_text_input_v3_commit :: proc "contextless" (ti: rawptr) {
	wl_proxy_marshal_flags(ti, 7, nil, wl_proxy_get_version(ti), 0)
}

@(private = "file")
zwp_text_input_v3_destroy :: proc "contextless" (ti: rawptr) {
	wl_proxy_marshal_flags(ti, 0, nil, wl_proxy_get_version(ti), WL_MARSHAL_FLAG_DESTROY)
}

// ------------------------------------------------------------ listeners

Registry_Listener :: struct {
	global:        #type proc "c" (data: rawptr, registry: rawptr, name: u32, iface: cstring, version: u32),
	global_remove: #type proc "c" (data: rawptr, registry: rawptr, name: u32),
}

Seat_Listener :: struct {
	capabilities: #type proc "c" (data: rawptr, seat: rawptr, capabilities: u32),
	name:         #type proc "c" (data: rawptr, seat: rawptr, name: cstring),
}

Keyboard_Listener :: struct {
	keymap:      #type proc "c" (data: rawptr, kb: rawptr, format: u32, fd: i32, size: u32),
	enter:       #type proc "c" (data: rawptr, kb: rawptr, serial: u32, surface: rawptr, keys: rawptr),
	leave:       #type proc "c" (data: rawptr, kb: rawptr, serial: u32, surface: rawptr),
	key:         #type proc "c" (data: rawptr, kb: rawptr, serial: u32, time: u32, key: u32, state: u32),
	modifiers:   #type proc "c" (data: rawptr, kb: rawptr, serial: u32, depressed: u32, latched: u32, locked: u32, group: u32),
	repeat_info: #type proc "c" (data: rawptr, kb: rawptr, rate: i32, delay: i32),
}

Pointer_Listener :: struct {
	enter:                   #type proc "c" (data: rawptr, pointer: rawptr, serial: u32, surface: rawptr, x: i32, y: i32),
	leave:                   #type proc "c" (data: rawptr, pointer: rawptr, serial: u32, surface: rawptr),
	motion:                  #type proc "c" (data: rawptr, pointer: rawptr, time: u32, x: i32, y: i32),
	button:                  #type proc "c" (data: rawptr, pointer: rawptr, serial: u32, time: u32, button: u32, state: u32),
	axis:                    #type proc "c" (data: rawptr, pointer: rawptr, time: u32, axis: u32, value: i32),
	frame:                   #type proc "c" (data: rawptr, pointer: rawptr),
	axis_source:             #type proc "c" (data: rawptr, pointer: rawptr, source: u32),
	axis_stop:               #type proc "c" (data: rawptr, pointer: rawptr, time: u32, axis: u32),
	axis_discrete:           #type proc "c" (data: rawptr, pointer: rawptr, axis: u32, discrete: i32),
	axis_value120:           #type proc "c" (data: rawptr, pointer: rawptr, axis: u32, value120: i32),
	axis_relative_direction: #type proc "c" (data: rawptr, pointer: rawptr, axis: u32, direction: u32),
	warp:                    #type proc "c" (data: rawptr, pointer: rawptr, x: i32, y: i32),
}

Data_Device_Listener :: struct {
	data_offer: #type proc "c" (data: rawptr, dev: rawptr, id: rawptr),
	enter:      #type proc "c" (data: rawptr, dev: rawptr, serial: u32, surface: rawptr, x: i32, y: i32, id: rawptr),
	leave:      #type proc "c" (data: rawptr, dev: rawptr),
	motion:     #type proc "c" (data: rawptr, dev: rawptr, time: u32, x: i32, y: i32),
	drop:       #type proc "c" (data: rawptr, dev: rawptr),
	selection:  #type proc "c" (data: rawptr, dev: rawptr, id: rawptr),
}

Data_Offer_Listener :: struct {
	offer:          #type proc "c" (data: rawptr, offer: rawptr, mime: cstring),
	source_actions: #type proc "c" (data: rawptr, offer: rawptr, actions: u32),
	action:         #type proc "c" (data: rawptr, offer: rawptr, action: u32),
}

Data_Source_Listener :: struct {
	target:             #type proc "c" (data: rawptr, source: rawptr, mime: cstring),
	send:               #type proc "c" (data: rawptr, source: rawptr, mime: cstring, fd: i32),
	cancelled:          #type proc "c" (data: rawptr, source: rawptr),
	dnd_drop_performed: #type proc "c" (data: rawptr, source: rawptr),
	dnd_finished:       #type proc "c" (data: rawptr, source: rawptr),
	action:             #type proc "c" (data: rawptr, source: rawptr, action: u32),
}

Xdg_Wm_Base_Listener :: struct {
	ping: #type proc "c" (data: rawptr, wm: rawptr, serial: u32),
}

Xdg_Surface_Listener :: struct {
	configure: #type proc "c" (data: rawptr, surface: rawptr, serial: u32),
}

Xdg_Toplevel_Listener :: struct {
	configure:         #type proc "c" (data: rawptr, toplevel: rawptr, width: i32, height: i32, states: rawptr),
	close:             #type proc "c" (data: rawptr, toplevel: rawptr),
	configure_bounds:  #type proc "c" (data: rawptr, toplevel: rawptr, width: i32, height: i32),
	wm_capabilities:   #type proc "c" (data: rawptr, toplevel: rawptr, capabilities: rawptr),
}

Primary_Device_Listener :: struct {
	data_offer: #type proc "c" (data: rawptr, dev: rawptr, id: rawptr),
	selection:  #type proc "c" (data: rawptr, dev: rawptr, id: rawptr),
}

Primary_Offer_Listener :: struct {
	offer: #type proc "c" (data: rawptr, offer: rawptr, mime: cstring),
}

Primary_Source_Listener :: struct {
	send:      #type proc "c" (data: rawptr, source: rawptr, mime: cstring, fd: i32),
	cancelled: #type proc "c" (data: rawptr, source: rawptr),
}

Decoration_Listener :: struct {
	configure: #type proc "c" (data: rawptr, deco: rawptr, mode: u32),
}

Output_Listener :: struct {
	geometry: #type proc "c" (data: rawptr, output: rawptr, x: i32, y: i32, physical_width: i32, physical_height: i32, subpixel: i32, make: cstring, model: cstring, transform: i32),
	mode:     #type proc "c" (data: rawptr, output: rawptr, flags: u32, width: i32, height: i32, refresh: i32),
	done:     #type proc "c" (data: rawptr, output: rawptr),
	scale:    #type proc "c" (data: rawptr, output: rawptr, factor: i32),
}

Text_Input_Listener :: struct {
	enter:                   #type proc "c" (data: rawptr, ti: rawptr, surface: rawptr),
	leave:                   #type proc "c" (data: rawptr, ti: rawptr, surface: rawptr),
	preedit_string:          #type proc "c" (data: rawptr, ti: rawptr, text: cstring, cursor_begin: i32, cursor_end: i32),
	commit_string:           #type proc "c" (data: rawptr, ti: rawptr, text: cstring),
	delete_surrounding_text: #type proc "c" (data: rawptr, ti: rawptr, before_length: u32, after_length: u32),
	done:                    #type proc "c" (data: rawptr, ti: rawptr, serial: u32),
	action:                  #type proc "c" (data: rawptr, ti: rawptr, action: u32, serial: u32),
	language:                #type proc "c" (data: rawptr, ti: rawptr, language: cstring),
	preedit_hint:            #type proc "c" (data: rawptr, ti: rawptr, start: u32, end: u32, hint: u32),
}

// ------------------------------------------------------------ state

MIME_UTF8_CHARSET :: u32(1)
MIME_UTF8_STRING  :: u32(2)
MIME_TEXT_PLAIN   :: u32(4)
MIME_STRING       :: u32(8)

POINTER_EVENT_FLAG_RELEASED :: u32(0)

BTN_LEFT   :: u32(0x110)
BTN_RIGHT  :: u32(0x111)
BTN_MIDDLE :: u32(0x112)

Wayland_Window :: struct {
	display:             rawptr,
	registry:            rawptr,
	compositor:          rawptr,
	shm:                 rawptr,
	xdg_wm_base:         rawptr,
	seat:                rawptr,
	keyboard:            rawptr,
	pointer:             rawptr,
	data_device_manager: rawptr,
	data_device:         rawptr,
	primary_manager:     rawptr,
	primary_device:      rawptr,
	decoration_manager:  rawptr,
	decoration:          rawptr,
	text_input_manager:  rawptr,
	text_input:          rawptr,
	surface:             rawptr,
	cursor_surface:      rawptr,
	xdg_surface:         rawptr,
	xdg_toplevel:        rawptr,

	egl_display: egl.Display,
	egl_config:  egl.Config,
	egl_context: egl.Context,
	egl_surface: egl.Surface,
	egl_window:  rawptr,

	gl_ok:       bool,
	configured:  bool,
	pending_w:   i32,
	pending_h:   i32,

	// Display refresh rate reported by wl_output modes.
	refresh_hz:    f32,
	outputs:       [8]rawptr,
	output_count:  int,
	output_listener: Output_Listener,

	// Keyboard state.
	xkb_context:      rawptr,
	xkb_keymap:       rawptr,
	xkb_state:        rawptr,
	keyboard_focused: bool,
	keys_down:        [256]bool,
	mods:             Mods,
	serial:           u32,
	repeat_rate:      i32,
	repeat_delay:     i32,
	repeat_xkb_key:   u32,
	repeat_active:    bool,
	repeat_next_ms:   f64,

	// Pointer state.
	pointer_x:       i32,
	pointer_y:       i32,
	pointer_entered: bool,
	cursor_theme:    rawptr,
	cursor:          ^Wl_Cursor,
	scroll_acc:      i32,

	// Selection state.
	clipboard_out:            [dynamic]u8,
	clipboard_in:             [dynamic]u8,
	clipboard_ready:          bool,
	clipboard_event_pending:  bool,
	clipboard_waiting:        bool,
	offer:                    rawptr,
	offer_pending:            rawptr,
	offer_mimes:              u32,
	sources:                  [8]rawptr,
	source_count:             int,
	primary_out:              [dynamic]u8,
	primary_in:               [dynamic]u8,
	primary_ready:            bool,
	primary_event_pending:    bool,
	primary_offer:            rawptr,
	primary_offer_pending:    rawptr,
	primary_offer_mimes:      u32,
	primary_sources:          [8]rawptr,
	primary_source_count:     int,
	decorations_requested:    bool,
	resize_to_apply:          bool,
	maximized:                bool,
	fullscreen:               bool,

	// IME state.
	ime_rect:            [4]i32,
	ime_have_rect:       bool,
	pending_preedit:     [256]u8,
	pending_preedit_len: int,
	has_pending_preedit: bool,
	pending_commit:      [1024]u8,
	pending_commit_len:  int,
	has_pending_commit:  bool,
	preedit_shown:       bool,

	// Events produced inside C callbacks are staged here and copied into the
	// window event list by wl_drain_stage, which runs with a normal context.
	stage:       [128]Event,
	stage_count: int,

	registry_listener:    Registry_Listener,
	seat_listener:        Seat_Listener,
	keyboard_listener:    Keyboard_Listener,
	pointer_listener:     Pointer_Listener,
	data_device_listener: Data_Device_Listener,
	data_offer_listener:  Data_Offer_Listener,
	data_source_listener: Data_Source_Listener,
	primary_device_listener: Primary_Device_Listener,
	primary_offer_listener:  Primary_Offer_Listener,
	primary_source_listener: Primary_Source_Listener,
	decoration_listener:  Decoration_Listener,
	xdg_wm_base_listener: Xdg_Wm_Base_Listener,
	xdg_surface_listener: Xdg_Surface_Listener,
	xdg_toplevel_listener: Xdg_Toplevel_Listener,
	text_input_listener:  Text_Input_Listener,
}

// ------------------------------------------------------------ helpers

@(private = "file")
stage_event :: proc "contextless" (ww: ^Wayland_Window, ev: Event) {
	if ww.stage_count < len(ww.stage) {
		ww.stage[ww.stage_count] = ev
		ww.stage_count += 1
	}
}

@(private = "file")
cstr_eq :: proc "contextless" (a: cstring, b: string) -> bool {
	if a == nil {
		return false
	}
	p := cast([^]u8)a
	bs := transmute([]u8)b
	for i in 0 ..< len(bs) {
		if p[i] == 0 || p[i] != bs[i] {
			return false
		}
	}
	return p[len(bs)] == 0
}

// copy_cstr copies a NUL terminated C string into dst, truncating on a UTF-8
// boundary. Returns the number of bytes copied.
@(private = "file")
copy_cstr :: proc "contextless" (dst: []u8, s: cstring) -> int {
	if s == nil {
		return 0
	}
	p := cast([^]u8)s
	n := 0
	for n < len(dst) {
		b := p[n]
		if b == 0 {
			return n
		}
		dst[n] = b
		n += 1
	}
	if p[n] != 0 {
		// Truncated: drop only a partial UTF-8 sequence at the tail.
		cut := n
		pos := cut
		for pos > 0 && (dst[pos - 1] & 0xC0) == 0x80 {
			pos -= 1
		}
		if pos > 0 {
			lead := dst[pos - 1]
			expected := 1
			if (lead & 0xF8) == 0xF0 {
				expected = 4
			} else if (lead & 0xF0) == 0xE0 {
				expected = 3
			} else if (lead & 0xE0) == 0xC0 {
				expected = 2
			}
			if cut - (pos - 1) < expected {
				cut = pos - 1
			}
		}
		n = cut
	}
	return n
}

@(private = "file")
fixed_to_int :: proc "contextless" (f: i32) -> i32 {
	return f >> 8
}

@(private = "file")
mods_from_xkb :: proc "contextless" (state: rawptr) -> Mods {
	if state == nil {
		return Mods{}
	}
	return Mods{
		ctrl  = xkb_state_mod_name_is_active(state, "Control", XKB_STATE_MODS_EFFECTIVE) > 0,
		shift = xkb_state_mod_name_is_active(state, "Shift", XKB_STATE_MODS_EFFECTIVE) > 0,
		alt   = xkb_state_mod_name_is_active(state, "Mod1", XKB_STATE_MODS_EFFECTIVE) > 0,
		super = xkb_state_mod_name_is_active(state, "Mod4", XKB_STATE_MODS_EFFECTIVE) > 0,
	}
}

@(private = "file")
xkb_level_cp :: proc "contextless" (ww: ^Wayland_Window, key: u32, layout: u32, level: u32) -> u32 {
	if ww.xkb_keymap == nil {
		return 0
	}
	syms_raw: rawptr
	if xkb_keymap_key_get_syms_by_level(ww.xkb_keymap, key, layout, level, &syms_raw) <= 0 || syms_raw == nil {
		return 0
	}
	syms := cast([^]u32)syms_raw
	return xkb_keysym_to_utf32(syms[0])
}

@(private = "file")
ime_rect_of :: proc "contextless" (ww: ^Wayland_Window) -> (x, y, width, height: i32) {
	if ww.ime_have_rect {
		return ww.ime_rect[0], ww.ime_rect[1], max(ww.ime_rect[2], 1), max(ww.ime_rect[3], 1)
	}
	return 0, 0, 1, 1
}

// ------------------------------------------------------------ callbacks

@(private = "file")
registry_global :: proc "c" (data: rawptr, registry: rawptr, name: u32, iface: cstring, version: u32) {
	w := cast(^Window)data
	ww := w.wl
	if cstr_eq(iface, "wl_compositor") {
		ww.compositor = wl_registry_bind(registry, name, &wl_compositor_interface, "wl_compositor", min(version, 4))
	} else if cstr_eq(iface, "wl_shm") {
		ww.shm = wl_registry_bind(registry, name, &wl_shm_interface, "wl_shm", 1)
	} else if cstr_eq(iface, "xdg_wm_base") {
		ww.xdg_wm_base = wl_registry_bind(registry, name, &xdg_wm_base_interface, "xdg_wm_base", min(version, 1))
		if ww.xdg_wm_base != nil {
			wl_proxy_add_listener(ww.xdg_wm_base, &ww.xdg_wm_base_listener, data)
		}
	} else if cstr_eq(iface, "wl_seat") {
		ww.seat = wl_registry_bind(registry, name, &wl_seat_interface, "wl_seat", min(version, 5))
		if ww.seat != nil {
			wl_proxy_add_listener(ww.seat, &ww.seat_listener, data)
		}
	} else if cstr_eq(iface, "wl_data_device_manager") {
		ww.data_device_manager = wl_registry_bind(registry, name, &wl_data_device_manager_interface, "wl_data_device_manager", min(version, 3))
	} else if cstr_eq(iface, "zwp_primary_selection_device_manager_v1") {
		ww.primary_manager = wl_registry_bind(registry, name, &zwp_primary_selection_device_manager_v1_interface, "zwp_primary_selection_device_manager_v1", min(version, 1))
	} else if cstr_eq(iface, "zxdg_decoration_manager_v1") {
		ww.decoration_manager = wl_registry_bind(registry, name, &zxdg_decoration_manager_v1_interface, "zxdg_decoration_manager_v1", min(version, 2))
	} else if cstr_eq(iface, "zwp_text_input_manager_v3") {
		ww.text_input_manager = wl_registry_bind(registry, name, &zwp_text_input_manager_v3_interface, "zwp_text_input_manager_v3", min(version, 1))
	} else if cstr_eq(iface, "wl_output") {
		out := wl_registry_bind(registry, name, &wl_output_interface, "wl_output", min(version, 2))
		if out != nil {
			wl_proxy_add_listener(out, &ww.output_listener, data)
			if ww.output_count < len(ww.outputs) {
				ww.outputs[ww.output_count] = out
				ww.output_count += 1
			}
		}
	}
}

@(private = "file")
output_geometry :: proc "c" (data: rawptr, output: rawptr, x: i32, y: i32, physical_width: i32, physical_height: i32, subpixel: i32, make: cstring, model: cstring, transform: i32) {
}

@(private = "file")
output_mode :: proc "c" (data: rawptr, output: rawptr, flags: u32, width: i32, height: i32, refresh: i32) {
	w := cast(^Window)data
	ww := w.wl
	// WL_OUTPUT_MODE_CURRENT is flag 1; refresh is in millihertz.
	if flags & 1 != 0 && refresh > 0 {
		hz := f32(refresh) / 1000.0
		if hz > ww.refresh_hz {
			ww.refresh_hz = hz
		}
	}
}

@(private = "file")
output_done :: proc "c" (data: rawptr, output: rawptr) {
}

@(private = "file")
output_scale :: proc "c" (data: rawptr, output: rawptr, factor: i32) {
}

@(private = "file")
registry_global_remove :: proc "c" (data: rawptr, registry: rawptr, name: u32) {
}

@(private = "file")
seat_capabilities :: proc "c" (data: rawptr, seat: rawptr, capabilities: u32) {
	w := cast(^Window)data
	ww := w.wl
	if capabilities & 1 != 0 && ww.pointer == nil {
		ww.pointer = wl_seat_get_pointer(ww.seat)
		if ww.pointer != nil {
			wl_proxy_add_listener(ww.pointer, &ww.pointer_listener, data)
		}
	}
	if capabilities & 2 != 0 && ww.keyboard == nil {
		ww.keyboard = wl_seat_get_keyboard(ww.seat)
		if ww.keyboard != nil {
			wl_proxy_add_listener(ww.keyboard, &ww.keyboard_listener, data)
		}
	}
}

@(private = "file")
seat_name :: proc "c" (data: rawptr, seat: rawptr, name: cstring) {
}

@(private = "file")
keyboard_keymap :: proc "c" (data: rawptr, kb: rawptr, format: u32, fd: i32, size: u32) {
	w := cast(^Window)data
	ww := w.wl
	if format != 1 || size == 0 || ww.xkb_context == nil {
		sys.close(fd)
		return
	}
	mapped := sys.mmap(nil, uint(size), sys.PROT_READ, sys.MAP_PRIVATE, fd, 0)
	if mapped == nil || int(uintptr(mapped)) == -1 {
		sys.close(fd)
		return
	}
	km := xkb_keymap_new_from_string(ww.xkb_context, cast(cstring)mapped, XKB_KEYMAP_FORMAT_TEXT_V1, 0)
	sys.munmap(mapped, uint(size))
	sys.close(fd)
	if km == nil {
		return
	}
	st := xkb_state_new(km)
	if st == nil {
		xkb_keymap_unref(km)
		return
	}
	if ww.xkb_state != nil {
		xkb_state_unref(ww.xkb_state)
	}
	if ww.xkb_keymap != nil {
		xkb_keymap_unref(ww.xkb_keymap)
	}
	ww.xkb_keymap = km
	ww.xkb_state = st
	ww.mods = mods_from_xkb(st)
}

@(private = "file")
keyboard_enter :: proc "c" (data: rawptr, kb: rawptr, serial: u32, surface: rawptr, keys: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	ww.serial = serial
	ww.keyboard_focused = true
	stage_event(ww, Event{kind = .Focus_In})
	if ww.text_input != nil {
		zwp_text_input_v3_enable(ww.text_input)
		x, y, rw, rh := ime_rect_of(ww)
		zwp_text_input_v3_set_cursor_rectangle(ww.text_input, x, y, rw, rh)
		zwp_text_input_v3_commit(ww.text_input)
	}
}

@(private = "file")
keyboard_leave :: proc "c" (data: rawptr, kb: rawptr, serial: u32, surface: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	ww.serial = serial
	ww.keyboard_focused = false
	ww.repeat_active = false
	ww.keys_down = {}
	stage_event(ww, Event{kind = .Focus_Out})
	if ww.text_input != nil {
		zwp_text_input_v3_disable(ww.text_input)
		zwp_text_input_v3_commit(ww.text_input)
	}
	if ww.preedit_shown {
		ww.preedit_shown = false
		stage_event(ww, Event{kind = .Ime_Preedit})
	}
}

@(private = "file")
keyboard_key :: proc "c" (data: rawptr, kb: rawptr, serial: u32, time: u32, key: u32, state: u32) {
	w := cast(^Window)data
	ww := w.wl
	ww.serial = serial
	if ww.xkb_state == nil {
		return
	}
	// Wayland delivers evdev key codes; xkbcommon key codes are evdev + 8.
	xkb_key := key + 8
	down := state == 1
	// Read keysym, text, and layout alternatives before updating key state so
	// the event itself does not change the result.
	sym := xkb_state_key_get_one_sym(ww.xkb_state, xkb_key)
	layout := xkb_state_key_get_layout(ww.xkb_state, xkb_key)
	info := Key_Info{
		keysym   = u64(sym),
		keycode  = xkb_key,
		mods     = ww.mods,
		pressed  = down,
		unshifted = xkb_level_cp(ww, xkb_key, layout, 0),
		shifted   = xkb_level_cp(ww, xkb_key, layout, 1),
		base      = xkb_level_cp(ww, xkb_key, 0, 0),
	}
	n := xkb_state_key_get_utf8(ww.xkb_state, xkb_key, &info.text[0], uint(len(info.text)))
	if n > 0 {
		info.text_len = min(int(n), len(info.text))
	}
	fresh := true
	if down {
		if key < u32(len(ww.keys_down)) {
			if ww.keys_down[key] {
				info.event_type = 2
				fresh = false
			} else {
				info.event_type = 1
			}
			ww.keys_down[key] = true
		} else {
			info.event_type = 1
		}
		xkb_state_update_key(ww.xkb_state, xkb_key, XKB_KEY_DOWN)
	} else {
		info.event_type = 3
		if key < u32(len(ww.keys_down)) {
			ww.keys_down[key] = false
		}
		xkb_state_update_key(ww.xkb_state, xkb_key, XKB_KEY_UP)
		if ww.repeat_active && ww.repeat_xkb_key == xkb_key {
			ww.repeat_active = false
		}
	}
	ww.mods = mods_from_xkb(ww.xkb_state)
	info.mods = ww.mods
	if down && fresh && ww.repeat_rate > 0 && repeatable_keysym(u64(sym)) {
		ww.repeat_active = true
		ww.repeat_xkb_key = xkb_key
		ww.repeat_next_ms = now_ms() + f64(max(ww.repeat_delay, 0))
	}
	stage_event(ww, Event{kind = .Key, key = info, mods = info.mods})
}

@(private = "file")
keyboard_modifiers :: proc "c" (data: rawptr, kb: rawptr, serial: u32, depressed: u32, latched: u32, locked: u32, group: u32) {
	w := cast(^Window)data
	ww := w.wl
	ww.serial = serial
	if ww.xkb_state == nil {
		return
	}
	xkb_state_update_mask(ww.xkb_state, depressed, latched, locked, 0, 0, group)
	ww.mods = mods_from_xkb(ww.xkb_state)
}

@(private = "file")
now_ms :: proc "contextless" () -> f64 {
	return f64(time.now()._nsec) / 1.0e6
}

@(private = "file")
repeatable_keysym :: proc "contextless" (ks: u64) -> bool {
	switch ks {
	case 0xFFE1 ..= 0xFFEE, 0xFF14, 0xFF7F, 0xFE03, 0xFE11, 0xFF7E:
		return false
	}
	return ks != 0
}

@(private = "file")
keyboard_repeat_info :: proc "c" (data: rawptr, kb: rawptr, rate: i32, delay: i32) {
	w := cast(^Window)data
	ww := w.wl
	ww.repeat_rate = rate
	ww.repeat_delay = delay
	if rate <= 0 {
		ww.repeat_active = false
	}
}

@(private = "file")
pointer_enter :: proc "c" (data: rawptr, pointer: rawptr, serial: u32, surface: rawptr, x: i32, y: i32) {
	w := cast(^Window)data
	ww := w.wl
	ww.serial = serial
	ww.pointer_entered = true
	ww.pointer_x = fixed_to_int(x)
	ww.pointer_y = fixed_to_int(y)
	if ww.pointer != nil && ww.cursor_surface != nil && ww.cursor != nil && ww.cursor.image_count > 0 && ww.cursor.images != nil {
		img := ww.cursor.images[0]
		if img != nil {
			buf := wl_cursor_image_get_buffer(img)
			wl_pointer_set_cursor(ww.pointer, serial, ww.cursor_surface, i32(img.hotspot_x), i32(img.hotspot_y))
			wl_surface_attach(ww.cursor_surface, buf, 0, 0)
			wl_surface_damage(ww.cursor_surface, 0, 0, i32(img.width), i32(img.height))
			wl_surface_commit(ww.cursor_surface)
		}
	}
}

@(private = "file")
pointer_leave :: proc "c" (data: rawptr, pointer: rawptr, serial: u32, surface: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	ww.pointer_entered = false
}

@(private = "file")
pointer_motion :: proc "c" (data: rawptr, pointer: rawptr, time: u32, x: i32, y: i32) {
	w := cast(^Window)data
	ww := w.wl
	ww.pointer_x = fixed_to_int(x)
	ww.pointer_y = fixed_to_int(y)
	stage_event(ww, Event{
		kind = .Mouse_Motion,
		x = ww.pointer_x,
		y = ww.pointer_y,
		mods = ww.mods,
	})
}

@(private = "file")
pointer_button :: proc "c" (data: rawptr, pointer: rawptr, serial: u32, time: u32, button: u32, state: u32) {
	w := cast(^Window)data
	ww := w.wl
	ww.serial = serial
	if ww.pointer_entered {
		mods := ww.mods
		// Pointer events carry the current keyboard modifiers.
		pressed := state == 1
		btn := i32(0)
		switch button {
		case BTN_LEFT:
			btn = 1
		case BTN_RIGHT:
			btn = 3
		case BTN_MIDDLE:
			btn = 2
		}
		if btn != 0 {
			if pressed {
				stage_event(ww, Event{kind = .Mouse_Down, x = ww.pointer_x, y = ww.pointer_y, button = btn, mods = mods})
			} else {
				stage_event(ww, Event{kind = .Mouse_Up, x = ww.pointer_x, y = ww.pointer_y, button = btn, mods = mods})
			}
		}
	}
}

@(private = "file")
pointer_axis :: proc "c" (data: rawptr, pointer: rawptr, time: u32, axis: u32, value: i32) {
	w := cast(^Window)data
	ww := w.wl
	if axis != 0 {
		return
	}
	ww.scroll_acc += value
	for ww.scroll_acc >= 2560 {
		ww.scroll_acc -= 2560
		stage_event(ww, Event{kind = .Wheel, x = ww.pointer_x, y = ww.pointer_y, button = 5, mods = ww.mods})
	}
	for ww.scroll_acc <= -2560 {
		ww.scroll_acc += 2560
		stage_event(ww, Event{kind = .Wheel, x = ww.pointer_x, y = ww.pointer_y, button = 4, mods = ww.mods})
	}
}

@(private = "file")
pointer_noop :: proc "c" (data: rawptr, pointer: rawptr) {
}

@(private = "file")
pointer_axis_source :: proc "c" (data: rawptr, pointer: rawptr, source: u32) {
}

@(private = "file")
pointer_axis_stop :: proc "c" (data: rawptr, pointer: rawptr, time: u32, axis: u32) {
}

@(private = "file")
pointer_axis_discrete :: proc "c" (data: rawptr, pointer: rawptr, axis: u32, discrete: i32) {
}

@(private = "file")
pointer_axis_value120 :: proc "c" (data: rawptr, pointer: rawptr, axis: u32, value120: i32) {
}

@(private = "file")
pointer_axis_relative_direction :: proc "c" (data: rawptr, pointer: rawptr, axis: u32, direction: u32) {
}

@(private = "file")
pointer_warp :: proc "c" (data: rawptr, pointer: rawptr, x: i32, y: i32) {
}

@(private = "file")
data_device_data_offer :: proc "c" (data: rawptr, dev: rawptr, id: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	if id == nil {
		return
	}
	wl_proxy_add_listener(id, &ww.data_offer_listener, data)
	// Keep the selected offer alive until selection replaces it; only drop an
	// offer that was superseded before it ever became the selection.
	if ww.offer_pending != nil && ww.offer_pending != id && ww.offer_pending != ww.offer {
		wl_data_offer_destroy(ww.offer_pending)
	}
	ww.offer_pending = id
	ww.offer_mimes = 0
}

@(private = "file")
data_device_enter :: proc "c" (data: rawptr, dev: rawptr, serial: u32, surface: rawptr, x: i32, y: i32, id: rawptr) {
}

@(private = "file")
data_device_leave :: proc "c" (data: rawptr, dev: rawptr) {
}

@(private = "file")
data_device_motion :: proc "c" (data: rawptr, dev: rawptr, time: u32, x: i32, y: i32) {
}

@(private = "file")
data_device_drop :: proc "c" (data: rawptr, dev: rawptr) {
}

@(private = "file")
data_device_selection :: proc "c" (data: rawptr, dev: rawptr, id: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	old := ww.offer
	ww.offer = id
	if old != nil && old != id {
		if ww.offer_pending == old {
			ww.offer_pending = nil
		}
		wl_data_offer_destroy(old)
	}
	if id == nil {
		ww.offer_mimes = 0
	}
}

@(private = "file")
data_offer_offer :: proc "c" (data: rawptr, offer: rawptr, mime: cstring) {
	w := cast(^Window)data
	ww := w.wl
	if offer != ww.offer_pending && offer != ww.offer {
		return
	}
	if cstr_eq(mime, "text/plain;charset=utf-8") || cstr_eq(mime, "text/plain;charset=UTF-8") {
		ww.offer_mimes |= MIME_UTF8_CHARSET
	} else if cstr_eq(mime, "UTF8_STRING") {
		ww.offer_mimes |= MIME_UTF8_STRING
	} else if cstr_eq(mime, "text/plain") {
		ww.offer_mimes |= MIME_TEXT_PLAIN
	} else if cstr_eq(mime, "STRING") {
		ww.offer_mimes |= MIME_STRING
	}
}

@(private = "file")
data_offer_source_actions :: proc "c" (data: rawptr, offer: rawptr, actions: u32) {
}

@(private = "file")
data_offer_action :: proc "c" (data: rawptr, offer: rawptr, action: u32) {
}

@(private = "file")
data_source_target :: proc "c" (data: rawptr, source: rawptr, mime: cstring) {
}

@(private = "file")
data_source_send :: proc "c" (data: rawptr, source: rawptr, mime: cstring, fd: i32) {
	w := cast(^Window)data
	ww := w.wl
	sys.write_all(fd, ww.clipboard_out[:])
	sys.close(fd)
}

@(private = "file")
data_source_cancelled :: proc "c" (data: rawptr, source: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	if source == nil {
		return
	}
	for i in 0 ..< ww.source_count {
		if ww.sources[i] == source {
			for j in i ..< ww.source_count - 1 {
				ww.sources[j] = ww.sources[j + 1]
			}
			ww.source_count -= 1
			ww.sources[ww.source_count] = nil
			break
		}
	}
	wl_data_source_destroy(source)
}

@(private = "file")
data_source_noop :: proc "c" (data: rawptr, source: rawptr) {
}

@(private = "file")
data_source_action :: proc "c" (data: rawptr, source: rawptr, action: u32) {
}

@(private = "file")
primary_device_data_offer :: proc "c" (data: rawptr, dev: rawptr, id: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	if id == nil {
		return
	}
	wl_proxy_add_listener(id, &ww.primary_offer_listener, data)
	if ww.primary_offer_pending != nil && ww.primary_offer_pending != id && ww.primary_offer_pending != ww.primary_offer {
		wl_primary_selection_offer_destroy(ww.primary_offer_pending)
	}
	ww.primary_offer_pending = id
	ww.primary_offer_mimes = 0
}

@(private = "file")
primary_device_selection :: proc "c" (data: rawptr, dev: rawptr, id: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	old := ww.primary_offer
	ww.primary_offer = id
	if old != nil && old != id {
		if ww.primary_offer_pending == old {
			ww.primary_offer_pending = nil
		}
		wl_primary_selection_offer_destroy(old)
	}
	if id == nil {
		ww.primary_offer_mimes = 0
	}
}

@(private = "file")
primary_offer_offer :: proc "c" (data: rawptr, offer: rawptr, mime: cstring) {
	w := cast(^Window)data
	ww := w.wl
	if offer != ww.primary_offer_pending && offer != ww.primary_offer {
		return
	}
	if cstr_eq(mime, "text/plain;charset=utf-8") || cstr_eq(mime, "text/plain;charset=UTF-8") {
		ww.primary_offer_mimes |= MIME_UTF8_CHARSET
	} else if cstr_eq(mime, "UTF8_STRING") {
		ww.primary_offer_mimes |= MIME_UTF8_STRING
	} else if cstr_eq(mime, "text/plain") {
		ww.primary_offer_mimes |= MIME_TEXT_PLAIN
	} else if cstr_eq(mime, "STRING") {
		ww.primary_offer_mimes |= MIME_STRING
	}
}

@(private = "file")
primary_source_send :: proc "c" (data: rawptr, source: rawptr, mime: cstring, fd: i32) {
	w := cast(^Window)data
	ww := w.wl
	sys.write_all(fd, ww.primary_out[:])
	sys.close(fd)
}

@(private = "file")
primary_source_cancelled :: proc "c" (data: rawptr, source: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	if source == nil {
		return
	}
	for i in 0 ..< ww.primary_source_count {
		if ww.primary_sources[i] == source {
			for j in i ..< ww.primary_source_count - 1 {
				ww.primary_sources[j] = ww.primary_sources[j + 1]
			}
			ww.primary_source_count -= 1
			ww.primary_sources[ww.primary_source_count] = nil
			break
		}
	}
	wl_primary_selection_source_destroy(source)
}

@(private = "file")
decoration_configure :: proc "c" (data: rawptr, deco: rawptr, mode: u32) {
	w := cast(^Window)data
	ww := w.wl
	// The compositor decides the effective mode; remember whether it is
	// server side so no client decoration is drawn over it.
	ww.decorations_requested = mode == 2
}

@(private = "file")
xdg_wm_base_ping :: proc "c" (data: rawptr, wm: rawptr, serial: u32) {
	xdg_wm_base_pong(wm, serial)
}

@(private = "file")
xdg_surface_configure :: proc "c" (data: rawptr, surface: rawptr, serial: u32) {
	w := cast(^Window)data
	ww := w.wl
	xdg_surface_ack_configure(ww.xdg_surface, serial)
	if ww.pending_w > 0 && ww.pending_h > 0 && (ww.pending_w != w.width || ww.pending_h != w.height) {
		w.width = ww.pending_w
		w.height = ww.pending_h
		if ww.egl_window != nil {
			wl_egl_window_resize(ww.egl_window, w.width, w.height, 0, 0)
		}
		stage_event(ww, Event{kind = .Resize, width = w.width, height = w.height})
	}
	if ww.resize_to_apply {
		// Restore free resizing once the requested size has been applied.
		ww.resize_to_apply = false
		xdg_toplevel_set_min_size(ww.xdg_toplevel, 160, 100)
		xdg_toplevel_set_max_size(ww.xdg_toplevel, 0, 0)
	}
	ww.pending_w = 0
	ww.pending_h = 0
	ww.configured = true
	stage_event(ww, Event{kind = .Expose})
	if ww.surface != nil {
		wl_surface_commit(ww.surface)
	}
}

@(private = "file")
xdg_toplevel_configure :: proc "c" (data: rawptr, toplevel: rawptr, width: i32, height: i32, states: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	if width > 0 && height > 0 {
		ww.pending_w = width
		ww.pending_h = height
	}
	ww.maximized = false
	ww.fullscreen = false
	if arr := cast(^Wl_Array)states; arr != nil && arr.data != nil {
		n := int(arr.size) / 4
		vals := cast([^]u32)arr.data
		for i in 0 ..< n {
			switch vals[i] {
			case 1:
				ww.maximized = true
			case 2:
				ww.fullscreen = true
			}
		}
	}
}

@(private = "file")
xdg_toplevel_close :: proc "c" (data: rawptr, toplevel: rawptr) {
	w := cast(^Window)data
	ww := w.wl
	w.should_close = true
	stage_event(ww, Event{kind = .Close})
}

@(private = "file")
xdg_toplevel_configure_bounds :: proc "c" (data: rawptr, toplevel: rawptr, width: i32, height: i32) {
}

@(private = "file")
xdg_toplevel_wm_capabilities :: proc "c" (data: rawptr, toplevel: rawptr, capabilities: rawptr) {
}

@(private = "file")
text_input_enter :: proc "c" (data: rawptr, ti: rawptr, surface: rawptr) {
}

@(private = "file")
text_input_leave :: proc "c" (data: rawptr, ti: rawptr, surface: rawptr) {
}

@(private = "file")
text_input_preedit_string :: proc "c" (data: rawptr, ti: rawptr, text: cstring, cursor_begin: i32, cursor_end: i32) {
	w := cast(^Window)data
	ww := w.wl
	ww.has_pending_preedit = true
	ww.pending_preedit_len = copy_cstr(ww.pending_preedit[:], text)
}

@(private = "file")
text_input_commit_string :: proc "c" (data: rawptr, ti: rawptr, text: cstring) {
	w := cast(^Window)data
	ww := w.wl
	if text == nil {
		return
	}
	ww.has_pending_commit = true
	ww.pending_commit_len = copy_cstr(ww.pending_commit[:], text)
}

@(private = "file")
text_input_delete_surrounding_text :: proc "c" (data: rawptr, ti: rawptr, before_length: u32, after_length: u32) {
}

@(private = "file")
text_input_done :: proc "c" (data: rawptr, ti: rawptr, serial: u32) {
	w := cast(^Window)data
	ww := w.wl
	if ww.has_pending_preedit {
		ww.has_pending_preedit = false
		ev := Event{kind = .Ime_Preedit}
		n := min(ww.pending_preedit_len, len(ev.text))
		for i in 0 ..< n {
			ev.text[i] = ww.pending_preedit[i]
		}
		ev.text_len = n
		ww.preedit_shown = n > 0
		stage_event(ww, ev)
	}
	if ww.has_pending_commit {
		ww.has_pending_commit = false
		off := 0
		for off < ww.pending_commit_len {
			ev := Event{kind = .Ime_Commit}
			n := min(ww.pending_commit_len - off, len(ev.text))
			// Do not split a UTF-8 sequence across events.
			for n > 0 && off + n < ww.pending_commit_len && (ww.pending_commit[off + n] & 0xC0) == 0x80 {
				n -= 1
			}
			if n <= 0 {
				n = min(ww.pending_commit_len - off, len(ev.text))
			}
			for i in 0 ..< n {
				ev.text[i] = ww.pending_commit[off + i]
			}
			ev.text_len = n
			stage_event(ww, ev)
			off += n
		}
		ww.pending_commit_len = 0
	}
}

@(private = "file")
text_input_action :: proc "c" (data: rawptr, ti: rawptr, action: u32, serial: u32) {
}

@(private = "file")
text_input_language :: proc "c" (data: rawptr, ti: rawptr, language: cstring) {
}

@(private = "file")
text_input_preedit_hint :: proc "c" (data: rawptr, ti: rawptr, start: u32, end: u32, hint: u32) {
}

// ------------------------------------------------------------ GL loader

@(private = "file")
wl_gl_proc_loader :: proc(p: rawptr, name: cstring) {
	(cast(^rawptr)p)^ = egl.GetProcAddress(name)
}

// ------------------------------------------------------------ backend API

@(private = "file")
drain_stage :: proc(w: ^Window) {
	ww := w.wl
	for i in 0 ..< ww.stage_count {
		append(&w.events, ww.stage[i])
	}
	ww.stage_count = 0
}

// wl_create connects to the Wayland display named by WAYLAND_DISPLAY, binds
// the required globals, creates the xdg shell toplevel and EGL window, and
// makes an OpenGL 3.3 context current. Returns "" on success or an error.
wl_create :: proc(w: ^Window, title: string) -> string {
	ww := new(Wayland_Window)
	w.wl = ww
	ww.repeat_rate = 25
	ww.repeat_delay = 400

	ww.registry_listener = Registry_Listener{global = registry_global, global_remove = registry_global_remove}
	ww.output_listener = Output_Listener{geometry = output_geometry, mode = output_mode, done = output_done, scale = output_scale}
	ww.seat_listener = Seat_Listener{capabilities = seat_capabilities, name = seat_name}
	ww.keyboard_listener = Keyboard_Listener{
		keymap      = keyboard_keymap,
		enter       = keyboard_enter,
		leave       = keyboard_leave,
		key         = keyboard_key,
		modifiers   = keyboard_modifiers,
		repeat_info = keyboard_repeat_info,
	}
	ww.pointer_listener = Pointer_Listener{
		enter                   = pointer_enter,
		leave                   = pointer_leave,
		motion                  = pointer_motion,
		button                  = pointer_button,
		axis                    = pointer_axis,
		frame                   = pointer_noop,
		axis_source             = pointer_axis_source,
		axis_stop               = pointer_axis_stop,
		axis_discrete           = pointer_axis_discrete,
		axis_value120           = pointer_axis_value120,
		axis_relative_direction = pointer_axis_relative_direction,
		warp                    = pointer_warp,
	}
	ww.data_device_listener = Data_Device_Listener{
		data_offer = data_device_data_offer,
		enter      = data_device_enter,
		leave      = data_device_leave,
		motion     = data_device_motion,
		drop       = data_device_drop,
		selection  = data_device_selection,
	}
	ww.data_offer_listener = Data_Offer_Listener{
		offer          = data_offer_offer,
		source_actions = data_offer_source_actions,
		action         = data_offer_action,
	}
	ww.data_source_listener = Data_Source_Listener{
		target             = data_source_target,
		send               = data_source_send,
		cancelled          = data_source_cancelled,
		dnd_drop_performed = data_source_noop,
		dnd_finished       = data_source_noop,
		action             = data_source_action,
	}
	ww.primary_device_listener = Primary_Device_Listener{
		data_offer = primary_device_data_offer,
		selection  = primary_device_selection,
	}
	ww.primary_offer_listener = Primary_Offer_Listener{offer = primary_offer_offer}
	ww.primary_source_listener = Primary_Source_Listener{
		send      = primary_source_send,
		cancelled = primary_source_cancelled,
	}
	ww.decoration_listener = Decoration_Listener{configure = decoration_configure}
	ww.xdg_wm_base_listener = Xdg_Wm_Base_Listener{ping = xdg_wm_base_ping}
	ww.xdg_surface_listener = Xdg_Surface_Listener{configure = xdg_surface_configure}
	ww.xdg_toplevel_listener = Xdg_Toplevel_Listener{
		configure        = xdg_toplevel_configure,
		close            = xdg_toplevel_close,
		configure_bounds = xdg_toplevel_configure_bounds,
		wm_capabilities  = xdg_toplevel_wm_capabilities,
	}
	ww.text_input_listener = Text_Input_Listener{
		enter                   = text_input_enter,
		leave                   = text_input_leave,
		preedit_string          = text_input_preedit_string,
		commit_string           = text_input_commit_string,
		delete_surrounding_text = text_input_delete_surrounding_text,
		done                    = text_input_done,
		action                  = text_input_action,
		language                = text_input_language,
		preedit_hint            = text_input_preedit_hint,
	}

	ww.xkb_context = xkb_context_new(0)
	if ww.xkb_context == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot create xkbcommon context"
	}

	dpy := wl_display_connect(nil)
	if dpy == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot connect to Wayland display"
	}
	ww.display = dpy

	reg := wl_display_get_registry(dpy)
	if reg == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot get Wayland registry"
	}
	ww.registry = reg
	wl_proxy_add_listener(reg, &ww.registry_listener, w)
	if wl_display_roundtrip(dpy) < 0 {
		wl_destroy(ww)
		w.wl = nil
		return "Wayland roundtrip failed"
	}
	if ww.compositor == nil || ww.xdg_wm_base == nil || ww.shm == nil {
		wl_destroy(ww)
		w.wl = nil
		return "Wayland compositor lacks required globals"
	}

	if ww.data_device_manager != nil && ww.seat != nil {
		ww.data_device = wl_data_device_manager_get_data_device(ww.data_device_manager, ww.seat)
		if ww.data_device != nil {
			wl_proxy_add_listener(ww.data_device, &ww.data_device_listener, w)
		}
	}
	if ww.primary_manager != nil && ww.seat != nil {
		ww.primary_device = wl_primary_selection_manager_get_device(ww.primary_manager, ww.seat)
		if ww.primary_device != nil {
			wl_proxy_add_listener(ww.primary_device, &ww.primary_device_listener, w)
		}
	}
	if ww.text_input_manager != nil && ww.seat != nil {
		ww.text_input = zwp_text_input_manager_v3_get_text_input(ww.text_input_manager, ww.seat)
		if ww.text_input != nil {
			wl_proxy_add_listener(ww.text_input, &ww.text_input_listener, w)
		}
	}
	// Second roundtrip receives seat capabilities and sets up input devices.
	if wl_display_roundtrip(dpy) < 0 {
		wl_destroy(ww)
		w.wl = nil
		return "Wayland input setup failed"
	}

	ww.surface = wl_compositor_create_surface(ww.compositor)
	if ww.surface == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot create Wayland surface"
	}
	ww.cursor_surface = wl_compositor_create_surface(ww.compositor)
	ww.xdg_surface = xdg_wm_base_get_xdg_surface(ww.xdg_wm_base, ww.surface)
	if ww.xdg_surface == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot create xdg surface"
	}
	wl_proxy_add_listener(ww.xdg_surface, &ww.xdg_surface_listener, w)
	ww.xdg_toplevel = xdg_surface_get_toplevel(ww.xdg_surface)
	if ww.xdg_toplevel == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot create xdg toplevel"
	}
	wl_proxy_add_listener(ww.xdg_toplevel, &ww.xdg_toplevel_listener, w)
	xdg_toplevel_set_app_id(ww.xdg_toplevel, "doggy")
	xdg_toplevel_set_min_size(ww.xdg_toplevel, 160, 100)
	wl_set_title(ww, title)
	if ww.decoration_manager != nil {
		ww.decoration = zxdg_decoration_manager_get_toplevel_decoration(ww.decoration_manager, ww.xdg_toplevel)
		if ww.decoration != nil {
			wl_proxy_add_listener(ww.decoration, &ww.decoration_listener, w)
		}
	}

	// Ask the compositor for the initial configure before creating EGL state
	// that depends on the final size.
	wl_surface_commit(ww.surface)

	edpy := egl.GetPlatformDisplay(.WAYLAND_KHR, rawptr(dpy), nil)
	if edpy == egl.NO_DISPLAY {
		wl_destroy(ww)
		w.wl = nil
		return "cannot get EGL display"
	}
	ww.egl_display = edpy
	major, minor: i32
	if !egl.Initialize(edpy, &major, &minor) {
		wl_destroy(ww)
		w.wl = nil
		return "eglInitialize failed"
	}
	if !egl.BindAPI(0x30A2) { // EGL_OPENGL_API
		wl_destroy(ww)
		w.wl = nil
		return "eglBindAPI failed"
	}
	// Ask for an alpha channel so the compositor blends the translucent
	// buffer when window.opacity is below 1.
	config_attribs := [?]i32{
		egl.SURFACE_TYPE, egl.WINDOW_BIT,
		egl.RENDERABLE_TYPE, egl.OPENGL_BIT,
		egl.RED_SIZE, 8,
		egl.GREEN_SIZE, 8,
		egl.BLUE_SIZE, 8,
		egl.ALPHA_SIZE, 8,
		egl.DEPTH_SIZE, 24,
		egl.NONE,
	}
	cfg: egl.Config
	ncfg: i32
	if !egl.ChooseConfig(edpy, &config_attribs[0], &cfg, 1, &ncfg) || ncfg < 1 {
		config_attribs_no_alpha := [?]i32{
			egl.SURFACE_TYPE, egl.WINDOW_BIT,
			egl.RENDERABLE_TYPE, egl.OPENGL_BIT,
			egl.RED_SIZE, 8,
			egl.GREEN_SIZE, 8,
			egl.BLUE_SIZE, 8,
			egl.DEPTH_SIZE, 24,
			egl.NONE,
		}
		if !egl.ChooseConfig(edpy, &config_attribs_no_alpha[0], &cfg, 1, &ncfg) || ncfg < 1 {
			wl_destroy(ww)
			w.wl = nil
			return "eglChooseConfig failed"
		}
	}
	ww.egl_config = cfg
	ewin := wl_egl_window_create(ww.surface, w.width, w.height)
	if ewin == nil {
		wl_destroy(ww)
		w.wl = nil
		return "cannot create wl_egl_window"
	}
	ww.egl_window = ewin
	esurf := egl.CreateWindowSurface(edpy, cfg, cast(egl.NativeWindowType)ewin, nil)
	if esurf == egl.NO_SURFACE {
		wl_destroy(ww)
		w.wl = nil
		return "eglCreateWindowSurface failed"
	}
	ww.egl_surface = esurf
	ctx_attribs := [?]i32{
		egl.CONTEXT_MAJOR_VERSION, 3,
		egl.CONTEXT_MINOR_VERSION, 3,
		egl.CONTEXT_OPENGL_PROFILE_MASK, egl.CONTEXT_OPENGL_CORE_PROFILE_BIT,
		egl.NONE,
	}
	ctx := egl.CreateContext(edpy, cfg, egl.NO_CONTEXT, &ctx_attribs[0])
	if ctx == egl.NO_CONTEXT {
		ctx = egl.CreateContext(edpy, cfg, egl.NO_CONTEXT, nil)
	}
	if ctx == egl.NO_CONTEXT {
		wl_destroy(ww)
		w.wl = nil
		return "eglCreateContext failed"
	}
	ww.egl_context = ctx
	if !egl.MakeCurrent(edpy, esurf, esurf, ctx) {
		wl_destroy(ww)
		w.wl = nil
		return "eglMakeCurrent failed"
	}
	egl.SwapInterval(edpy, 0)
	gl.load_up_to(3, 3, wl_gl_proc_loader)
	ww.gl_ok = true

	// Cursor theme uses the compositor shm global for cursor buffers.
	theme := wl_cursor_theme_load(nil, 24, ww.shm)
	if theme != nil {
		ww.cursor_theme = theme
		ww.cursor = wl_cursor_theme_get_cursor(theme, "left_ptr")
	}

	// Roundtrip delivers the initial configure, which may resize the window.
	if wl_display_roundtrip(dpy) < 0 {
		wl_destroy(ww)
		w.wl = nil
		return "Wayland configure failed"
	}
	drain_stage(w)
	wl_display_flush(dpy)
	return ""
}

wl_fd :: proc(ww: ^Wayland_Window) -> i32 {
	if ww == nil || ww.display == nil {
		return -1
	}
	return wl_display_get_fd(ww.display)
}

wl_tick :: proc(w: ^Window) {
	ww := w.wl
	if ww == nil || ww.display == nil || ww.xkb_state == nil || !ww.repeat_active || ww.repeat_rate <= 0 {
		return
	}
	now := now_ms()
	if now < ww.repeat_next_ms {
		return
	}
	xkb_key := ww.repeat_xkb_key
	sym := xkb_state_key_get_one_sym(ww.xkb_state, xkb_key)
	layout := xkb_state_key_get_layout(ww.xkb_state, xkb_key)
	info := Key_Info{
		keysym    = u64(sym),
		keycode   = xkb_key,
		mods      = ww.mods,
		pressed   = true,
		event_type = 2,
		unshifted = xkb_level_cp(ww, xkb_key, layout, 0),
		shifted   = xkb_level_cp(ww, xkb_key, layout, 1),
		base      = xkb_level_cp(ww, xkb_key, 0, 0),
	}
	n := xkb_state_key_get_utf8(ww.xkb_state, xkb_key, &info.text[0], uint(len(info.text)))
	if n > 0 {
		info.text_len = min(int(n), len(info.text))
	}
	stage_event(ww, Event{kind = .Key, key = info, mods = info.mods})
	drain_stage(w)
	interval := 1000.0 / f64(ww.repeat_rate)
	ww.repeat_next_ms += interval
	if ww.repeat_next_ms < now {
		ww.repeat_next_ms = now + interval
	}
}

wl_set_title :: proc(ww: ^Wayland_Window, title: string) {
	if ww == nil || ww.xdg_toplevel == nil || ww.display == nil {
		return
	}
	ctitle := strings.clone_to_cstring(title)
	defer delete(ctitle)
	xdg_toplevel_set_title(ww.xdg_toplevel, ctitle)
	wl_display_flush(ww.display)
}

// wl_set_decorations asks the compositor for server side decorations when
// enabled, or client side when disabled. Without xdg-decoration support the
// compositor keeps control and the request is ignored.
wl_set_decorations :: proc(w: ^Window, enabled: bool) {
	ww := w.wl
	if ww == nil || ww.decoration == nil {
		return
	}
	mode: u32 = 2 if enabled else 1
	zxdg_toplevel_decoration_set_mode(ww.decoration, mode)
	wl_display_flush(ww.display)
}

// wl_window_control maps shared window operations to xdg_toplevel requests.
// Move and Resize use the seat and serial from the last input event, so they
// are ignored before the first pointer or keyboard interaction.
wl_window_control :: proc(w: ^Window, action: Window_Control) {
	ww := w.wl
	if ww == nil || ww.xdg_toplevel == nil {
		return
	}
	switch action {
	case .Minimize:
		xdg_toplevel_set_minimized(ww.xdg_toplevel)
	case .Maximize:
		xdg_toplevel_set_maximized(ww.xdg_toplevel)
	case .Unmaximize:
		xdg_toplevel_unset_maximized(ww.xdg_toplevel)
	case .Toggle_Maximize:
		if ww.maximized {
			xdg_toplevel_unset_maximized(ww.xdg_toplevel)
		} else {
			xdg_toplevel_set_maximized(ww.xdg_toplevel)
		}
	case .Fullscreen, .Toggle_Fullscreen:
		if action == .Toggle_Fullscreen && ww.fullscreen {
			xdg_toplevel_unset_fullscreen(ww.xdg_toplevel)
		} else {
			xdg_toplevel_set_fullscreen(ww.xdg_toplevel)
		}
	case .Unfullscreen:
		xdg_toplevel_unset_fullscreen(ww.xdg_toplevel)
	case .Move:
		if ww.seat != nil && ww.serial != 0 {
			xdg_toplevel_move(ww.xdg_toplevel, ww.seat, ww.serial)
		}
	case .Resize:
		if ww.seat != nil && ww.serial != 0 {
			// bottom right corner edge bitmask
			xdg_toplevel_resize(ww.xdg_toplevel, ww.seat, ww.serial, 2 | 8)
		}
	}
	if ww.display != nil {
		wl_display_flush(ww.display)
	}
}

// wl_resize_request asks for a new toplevel size. Wayland has no direct
// client resize request, so the toplevel constraints are pinned to the
// requested size until the compositor answers with a configure, then restored
// to the normal minimum so the user can resize freely again.
wl_resize_request :: proc(w: ^Window, width, height: i32) {
	ww := w.wl
	if ww == nil || ww.xdg_toplevel == nil {
		return
	}
	nw := max(width, 160)
	nh := max(height, 100)
	ww.resize_to_apply = true
	xdg_toplevel_set_min_size(ww.xdg_toplevel, nw, nh)
	xdg_toplevel_set_max_size(ww.xdg_toplevel, nw, nh)
	wl_display_flush(ww.display)
}

wl_swap :: proc(w: ^Window) {
	ww := w.wl
	if ww == nil || !ww.gl_ok {
		return
	}
	egl.SwapBuffers(ww.egl_display, ww.egl_surface)
}

// wl_refresh_rate returns the highest current mode refresh rate in Hz seen on
// any wl_output, or 0 when no mode has been reported yet.
wl_refresh_rate :: proc(w: ^Window) -> f32 {
	ww := w.wl
	if ww == nil {
		return 0
	}
	return ww.refresh_hz
}

@(private = "file")
pick_mime :: proc(mimes: u32) -> (mime: cstring, ok: bool) {
	if mimes & MIME_UTF8_CHARSET != 0 {
		return "text/plain;charset=utf-8", true
	} else if mimes & MIME_UTF8_STRING != 0 {
		return "UTF8_STRING", true
	} else if mimes & MIME_TEXT_PLAIN != 0 {
		return "text/plain", true
	} else if mimes & MIME_STRING != 0 {
		return "STRING", true
	}
	return nil, false
}

@(private = "file")
read_selection_pipe :: proc(fd: i32, out: ^[dynamic]u8) {
	clear(out)
	buf: [4096]u8
	for {
		pfd: [1]sys.Pollfd
		pfd[0] = sys.Pollfd{fd = fd, events = sys.POLLIN}
		if sys.poll(&pfd[0], 1, 2000) <= 0 {
			break
		}
		n := sys.read(fd, &buf[0], uint(len(buf)))
		if n <= 0 {
			break
		}
		if len(out) + int(n) > 16 * 1024 * 1024 {
			break
		}
		for i in 0 ..< int(n) {
			append(out, buf[i])
		}
	}
}

wl_set_clipboard :: proc(w: ^Window, data: []u8, primary: bool) {
	ww := w.wl
	if ww == nil || ww.display == nil {
		return
	}
	if primary {
		if ww.primary_manager == nil || ww.primary_device == nil {
			return
		}
		clear(&ww.primary_out)
		for b in data {
			append(&ww.primary_out, b)
		}
		src := wl_primary_selection_manager_create_source(ww.primary_manager)
		if src == nil {
			return
		}
		wl_proxy_add_listener(src, &ww.primary_source_listener, w)
		for mime in ([4]cstring{"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "STRING"}) {
			wl_primary_selection_source_offer(src, mime)
		}
		if ww.primary_source_count < len(ww.primary_sources) {
			ww.primary_sources[ww.primary_source_count] = src
			ww.primary_source_count += 1
		}
		wl_primary_selection_device_set_selection(ww.primary_device, src, ww.serial)
		wl_display_flush(ww.display)
		return
	}
	if ww.data_device_manager == nil || ww.data_device == nil {
		return
	}
	clear(&ww.clipboard_out)
	for b in data {
		append(&ww.clipboard_out, b)
	}
	src := wl_data_device_manager_create_data_source(ww.data_device_manager)
	if src == nil {
		return
	}
	wl_proxy_add_listener(src, &ww.data_source_listener, w)
	for mime in ([4]cstring{"text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "STRING"}) {
		wl_data_source_offer(src, mime)
	}
	if ww.source_count < len(ww.sources) {
		ww.sources[ww.source_count] = src
		ww.source_count += 1
	}
	wl_data_device_set_selection(ww.data_device, src, ww.serial)
	wl_display_flush(ww.display)
}

wl_request_clipboard :: proc(w: ^Window, primary: bool) {
	ww := w.wl
	if ww == nil || ww.display == nil {
		return
	}
	if primary {
		ww.primary_ready = false
		ww.primary_event_pending = false
		if ww.primary_offer == nil || ww.primary_offer_mimes == 0 {
			return
		}
		mime, ok := pick_mime(ww.primary_offer_mimes)
		if !ok {
			return
		}
		fds: [2]i32
		if sys.pipe(&fds) != 0 {
			return
		}
		wl_primary_selection_offer_receive(ww.primary_offer, mime, fds[1])
		sys.close(fds[1])
		wl_display_flush(ww.display)
		read_selection_pipe(fds[0], &ww.primary_in)
		sys.close(fds[0])
		if len(ww.primary_in) > 0 {
			ww.primary_ready = true
			ww.primary_event_pending = true
		}
		return
	}
	ww.clipboard_waiting = false
	ww.clipboard_ready = false
	ww.clipboard_event_pending = false
	if ww.offer == nil || ww.offer_mimes == 0 {
		return
	}
	mime, ok := pick_mime(ww.offer_mimes)
	if !ok {
		return
	}
	fds: [2]i32
	if sys.pipe(&fds) != 0 {
		return
	}
	ww.clipboard_waiting = true
	wl_data_offer_receive(ww.offer, mime, fds[1])
	sys.close(fds[1])
	wl_display_flush(ww.display)
	read_selection_pipe(fds[0], &ww.clipboard_in)
	sys.close(fds[0])
	ww.clipboard_waiting = false
	if len(ww.clipboard_in) > 0 {
		ww.clipboard_ready = true
		ww.clipboard_event_pending = true
	}
}

wl_take_clipboard :: proc(w: ^Window) -> ([]u8, bool) {
	ww := w.wl
	if ww == nil {
		return nil, false
	}
	if ww.clipboard_ready {
		ww.clipboard_ready = false
		return ww.clipboard_in[:], true
	}
	if ww.primary_ready {
		ww.primary_ready = false
		return ww.primary_in[:], true
	}
	return nil, false
}

wl_set_ime_cursor :: proc(w: ^Window, x, y, width, height: i32) {
	ww := w.wl
	if ww == nil || ww.text_input == nil {
		return
	}
	nx := max(x, 0)
	ny := max(y, 0)
	nw := max(width, 1)
	nh := max(height, 1)
	if ww.ime_have_rect && ww.ime_rect[0] == nx && ww.ime_rect[1] == ny && ww.ime_rect[2] == nw && ww.ime_rect[3] == nh {
		return
	}
	ww.ime_rect = [4]i32{nx, ny, nw, nh}
	ww.ime_have_rect = true
	if ww.keyboard_focused {
		zwp_text_input_v3_set_cursor_rectangle(ww.text_input, nx, ny, nw, nh)
		zwp_text_input_v3_commit(ww.text_input)
		wl_display_flush(ww.display)
	}
}

wl_pump :: proc(w: ^Window) {
	ww := w.wl
	if ww == nil || ww.display == nil {
		return
	}
	dpy := ww.display
	display_failed := false

	for round in 0 ..< 8 {
		if wl_display_dispatch_pending(dpy) < 0 {
			display_failed = true
			break
		}
		if wl_display_prepare_read(dpy) != 0 {
			// Events are already queued; dispatch them on the next pass.
			continue
		}
		wl_display_flush(dpy)
		pfd: [1]sys.Pollfd
		pfd[0] = sys.Pollfd{fd = wl_display_get_fd(dpy), events = sys.POLLIN}
		read_ok := false
		if sys.poll(&pfd[0], 1, 0) > 0 && (pfd[0].revents & (sys.POLLIN | sys.POLLHUP | sys.POLLERR)) != 0 {
			if wl_display_read_events(dpy) < 0 {
				display_failed = true
				break
			}
			read_ok = true
		}
		if !read_ok {
			wl_display_cancel_read(dpy)
			break
		}
		_ = round
	}
	if !display_failed && wl_display_dispatch_pending(dpy) < 0 {
		display_failed = true
	}
	if display_failed {
		stage_event(ww, Event{kind = .Close})
		w.should_close = true
	}
	wl_display_flush(dpy)
	drain_stage(w)
	if ww.clipboard_event_pending {
		ww.clipboard_event_pending = false
		append(&w.events, Event{kind = .Clipboard})
	}
	if ww.primary_event_pending {
		ww.primary_event_pending = false
		append(&w.events, Event{kind = .Clipboard})
	}
}

@(private = "file")
wl_teardown :: proc(ww: ^Wayland_Window) {
	if ww == nil {
		return
	}
	// Tear down EGL while the Wayland surface and wl_egl_window still exist.
	if ww.egl_context != egl.NO_CONTEXT {
		egl.MakeCurrent(ww.egl_display, egl.NO_SURFACE, egl.NO_SURFACE, egl.NO_CONTEXT)
	}
	if ww.egl_surface != egl.NO_SURFACE {
		egl.DestroySurface(ww.egl_display, ww.egl_surface)
		ww.egl_surface = egl.NO_SURFACE
	}
	if ww.egl_context != egl.NO_CONTEXT {
		egl.DestroyContext(ww.egl_display, ww.egl_context)
		ww.egl_context = egl.NO_CONTEXT
	}
	if ww.egl_window != nil {
		wl_egl_window_destroy(ww.egl_window)
		ww.egl_window = nil
	}
	if ww.egl_display != egl.NO_DISPLAY {
		egl.Terminate(ww.egl_display)
		ww.egl_display = egl.NO_DISPLAY
	}
	if ww.cursor_theme != nil {
		wl_cursor_theme_destroy(ww.cursor_theme)
		ww.cursor_theme = nil
		ww.cursor = nil
	}
	if ww.text_input != nil {
		zwp_text_input_v3_destroy(ww.text_input)
		ww.text_input = nil
	}
	if ww.text_input_manager != nil {
		wl_proxy_destroy(ww.text_input_manager)
		ww.text_input_manager = nil
	}
	if ww.decoration != nil {
		zxdg_toplevel_decoration_destroy(ww.decoration)
		ww.decoration = nil
	}
	if ww.decoration_manager != nil {
		wl_proxy_destroy(ww.decoration_manager)
		ww.decoration_manager = nil
	}
	for ww.primary_source_count > 0 {
		ww.primary_source_count -= 1
		if ww.primary_sources[ww.primary_source_count] != nil {
			wl_primary_selection_source_destroy(ww.primary_sources[ww.primary_source_count])
			ww.primary_sources[ww.primary_source_count] = nil
		}
	}
	if ww.primary_offer_pending != nil && ww.primary_offer_pending != ww.primary_offer {
		wl_primary_selection_offer_destroy(ww.primary_offer_pending)
	}
	if ww.primary_offer != nil {
		wl_primary_selection_offer_destroy(ww.primary_offer)
		ww.primary_offer = nil
	}
	ww.primary_offer_pending = nil
	if ww.primary_device != nil {
		wl_proxy_destroy(ww.primary_device)
		ww.primary_device = nil
	}
	if ww.primary_manager != nil {
		wl_proxy_destroy(ww.primary_manager)
		ww.primary_manager = nil
	}
	for ww.source_count > 0 {
		ww.source_count -= 1
		if ww.sources[ww.source_count] != nil {
			wl_data_source_destroy(ww.sources[ww.source_count])
			ww.sources[ww.source_count] = nil
		}
	}
	if ww.offer_pending != nil && ww.offer_pending != ww.offer {
		wl_data_offer_destroy(ww.offer_pending)
	}
	if ww.offer != nil {
		wl_data_offer_destroy(ww.offer)
		ww.offer = nil
	}
	ww.offer_pending = nil
	if ww.data_device != nil {
		wl_proxy_destroy(ww.data_device)
		ww.data_device = nil
	}
	if ww.data_device_manager != nil {
		wl_proxy_destroy(ww.data_device_manager)
		ww.data_device_manager = nil
	}
	if ww.pointer != nil {
		wl_pointer_release(ww.pointer)
		ww.pointer = nil
	}
	if ww.keyboard != nil {
		wl_keyboard_release(ww.keyboard)
		ww.keyboard = nil
	}
	if ww.seat != nil {
		wl_proxy_destroy(ww.seat)
		ww.seat = nil
	}
	if ww.xdg_toplevel != nil {
		xdg_toplevel_destroy(ww.xdg_toplevel)
		ww.xdg_toplevel = nil
	}
	if ww.xdg_surface != nil {
		xdg_surface_destroy(ww.xdg_surface)
		ww.xdg_surface = nil
	}
	for i in 0 ..< ww.output_count {
		if ww.outputs[i] != nil {
			wl_proxy_destroy(ww.outputs[i])
			ww.outputs[i] = nil
		}
	}
	ww.output_count = 0
	if ww.cursor_surface != nil {
		wl_surface_destroy(ww.cursor_surface)
		ww.cursor_surface = nil
	}
	if ww.surface != nil {
		wl_surface_destroy(ww.surface)
		ww.surface = nil
	}
	if ww.xdg_wm_base != nil {
		wl_proxy_destroy(ww.xdg_wm_base)
		ww.xdg_wm_base = nil
	}
	if ww.compositor != nil {
		wl_proxy_destroy(ww.compositor)
		ww.compositor = nil
	}
	if ww.shm != nil {
		wl_proxy_destroy(ww.shm)
		ww.shm = nil
	}
	if ww.registry != nil {
		wl_proxy_destroy(ww.registry)
		ww.registry = nil
	}
	if ww.display != nil {
		wl_display_flush(ww.display)
		wl_display_disconnect(ww.display)
		ww.display = nil
	}
	if ww.xkb_state != nil {
		xkb_state_unref(ww.xkb_state)
		ww.xkb_state = nil
	}
	if ww.xkb_keymap != nil {
		xkb_keymap_unref(ww.xkb_keymap)
		ww.xkb_keymap = nil
	}
	if ww.xkb_context != nil {
		xkb_context_unref(ww.xkb_context)
		ww.xkb_context = nil
	}
	delete(ww.clipboard_out)
	delete(ww.clipboard_in)
	delete(ww.primary_out)
	delete(ww.primary_in)
}

wl_destroy :: proc(ww: ^Wayland_Window) {
	if ww == nil {
		return
	}
	wl_teardown(ww)
	free(ww)
}
