// Copyright (C) 2026 Xyragen
// SPDX-License-Identifier: GPL-3.0-or-later

// Paul Williams VT500 state machine parser.
//
// The transition table is built once from explicit range rules that mirror
// the VT500 parser table. Every byte is looked up in the table, so malformed
// or truncated sequences always land in a defined state and recover without
// hanging or corrupting memory. Ground state decodes UTF-8 into code points
// before dispatching printable characters.

package vt

// Note: the transition table is filled by init_parser_tables at package init.

MAX_PARAMS :: 32
MAX_SUB    :: 8
MAX_INTER  :: 16
OSC_MAX    :: 256 * 1024
DCS_MAX    :: 64 * 1024

// Param holds one semicolon separated parameter and its colon separated
// subparameters. vals[0..<n] are the values that were supplied; an omitted or
// empty value reads as 0.
Param :: struct {
	vals: [MAX_SUB]i32,
	n:    u8,
}

State :: enum u8 {
	Ground,
	Escape,
	EscapeIntermediate,
	CsiEntry,
	CsiParam,
	CsiIntermediate,
	CsiIgnore,
	DcsEntry,
	DcsParam,
	DcsIntermediate,
	DcsPassthrough,
	DcsIgnore,
	OscString,
	SosPmApcString,
}

Action :: enum u8 {
	None,
	Print,
	Execute,
	Clear,
	Collect,
	Param,
	EscDispatch,
	CsiDispatch,
	OscStart,
	OscPut,
	OscEnd,
	Hook,
	Put,
	Unhook,
}

Transition :: struct {
	action: Action,
	next:   State,
}

Print_Proc      :: #type proc(user: rawptr, cp: u32)
Execute_Proc    :: #type proc(user: rawptr, b: u8)
Esc_Proc        :: #type proc(user: rawptr, inter: []u8, final: u8)
Csi_Proc        :: #type proc(user: rawptr, priv: u8, params: []Param, inter: []u8, final: u8)
Osc_Proc        :: #type proc(user: rawptr, data: []u8)
Dcs_Hook_Proc   :: #type proc(user: rawptr, priv: u8, params: []Param, inter: []u8, final: u8)
Dcs_Unhook_Proc :: #type proc(user: rawptr)

// Emitter connects parser events to a consumer. Any callback may be nil.
Emitter :: struct {
	user:       rawptr,
	print:      Print_Proc,
	execute:    Execute_Proc,
	esc:        Esc_Proc,
	csi:        Csi_Proc,
	osc:        Osc_Proc,
	dcs_hook:   Dcs_Hook_Proc,
	dcs_unhook: Dcs_Unhook_Proc,
}

Parser :: struct {
	emitter:         Emitter,
	state:           State,
	priv:            u8,
	intermediates:   [MAX_INTER]u8,
	n_inter:         int,
	params:          [MAX_PARAMS]Param,
	n_params:        int,
	osc:             [dynamic]u8,
	dcs:             [dynamic]u8,
	osc_overflow:    bool,
	esc_from_string: bool, // ESC seen inside OSC/DCS/SOS; swallow the '\' of ST
	u8_cp:           u32,
	u8_rem:          int,
	u8_min:          u32,
	malformed:       u64,
}

@(private = "file")
tables_ready := false
@(private = "file")
trans: [State][128]Transition

@(private = "file")
set_range :: proc "contextless" (st: State, lo, hi: int, action: Action, next: State) {
	for b in lo ..= hi {
		trans[st][b] = Transition{action, next}
	}
}

// build_tables fills trans from the VT500 rules. Ranges are inclusive and
// match the standard parser table; anything not covered loops in place as a
// no-op so stray bytes cannot escape the machine.
@(private = "file")
build_tables :: proc "contextless" () {
	for i in 0 ..< int(State.SosPmApcString) + 1 {
		st := State(i)
		for b in 0 ..< 128 {
			trans[st][b] = Transition{.None, st}
		}
	}

	// Ground
	set_range(.Ground, 0x00, 0x17, .Execute, .Ground)
	set_range(.Ground, 0x18, 0x1A, .Execute, .Ground)
	set_range(.Ground, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.Ground, 0x1C, 0x1F, .Execute, .Ground)
	set_range(.Ground, 0x20, 0x7F, .Print, .Ground)

	// Escape
	set_range(.Escape, 0x00, 0x17, .Execute, .Escape)
	set_range(.Escape, 0x18, 0x1A, .Execute, .Ground)
	set_range(.Escape, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.Escape, 0x1C, 0x1F, .Execute, .Escape)
	set_range(.Escape, 0x20, 0x2F, .Collect, .EscapeIntermediate)
	set_range(.Escape, 0x30, 0x4F, .EscDispatch, .Ground)
	set_range(.Escape, 0x50, 0x50, .Clear, .DcsEntry) // 'P' DCS
	set_range(.Escape, 0x51, 0x57, .EscDispatch, .Ground)
	set_range(.Escape, 0x58, 0x58, .Clear, .SosPmApcString) // 'X' SOS
	set_range(.Escape, 0x59, 0x5A, .EscDispatch, .Ground)
	set_range(.Escape, 0x5B, 0x5B, .Clear, .CsiEntry) // '[' CSI
	set_range(.Escape, 0x5C, 0x5C, .EscDispatch, .Ground)
	set_range(.Escape, 0x5D, 0x5D, .OscStart, .OscString) // ']' OSC
	set_range(.Escape, 0x5E, 0x5F, .Clear, .SosPmApcString) // '^' PM, '_' APC
	set_range(.Escape, 0x60, 0x7E, .EscDispatch, .Ground)
	set_range(.Escape, 0x7F, 0x7F, .None, .Escape)

	// EscapeIntermediate
	set_range(.EscapeIntermediate, 0x00, 0x17, .Execute, .EscapeIntermediate)
	set_range(.EscapeIntermediate, 0x18, 0x1A, .Execute, .Ground)
	set_range(.EscapeIntermediate, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.EscapeIntermediate, 0x1C, 0x1F, .Execute, .EscapeIntermediate)
	set_range(.EscapeIntermediate, 0x20, 0x2F, .Collect, .EscapeIntermediate)
	set_range(.EscapeIntermediate, 0x30, 0x7E, .EscDispatch, .Ground)
	set_range(.EscapeIntermediate, 0x7F, 0x7F, .None, .EscapeIntermediate)

	// CsiEntry
	set_range(.CsiEntry, 0x00, 0x17, .Execute, .CsiEntry)
	set_range(.CsiEntry, 0x18, 0x1A, .Execute, .Ground)
	set_range(.CsiEntry, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.CsiEntry, 0x1C, 0x1F, .Execute, .CsiEntry)
	set_range(.CsiEntry, 0x20, 0x2F, .Collect, .CsiIntermediate)
	set_range(.CsiEntry, 0x30, 0x3B, .Param, .CsiParam)
	set_range(.CsiEntry, 0x3C, 0x3F, .Collect, .CsiParam)
	set_range(.CsiEntry, 0x40, 0x7E, .CsiDispatch, .Ground)
	set_range(.CsiEntry, 0x7F, 0x7F, .None, .CsiEntry)

	// CsiParam
	set_range(.CsiParam, 0x00, 0x17, .Execute, .CsiParam)
	set_range(.CsiParam, 0x18, 0x1A, .Execute, .Ground)
	set_range(.CsiParam, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.CsiParam, 0x1C, 0x1F, .Execute, .CsiParam)
	set_range(.CsiParam, 0x20, 0x2F, .Collect, .CsiIntermediate)
	set_range(.CsiParam, 0x30, 0x3B, .Param, .CsiParam)
	set_range(.CsiParam, 0x3C, 0x3F, .Collect, .CsiIgnore)
	set_range(.CsiParam, 0x40, 0x7E, .CsiDispatch, .Ground)
	set_range(.CsiParam, 0x7F, 0x7F, .None, .CsiParam)

	// CsiIntermediate
	set_range(.CsiIntermediate, 0x00, 0x17, .Execute, .CsiIntermediate)
	set_range(.CsiIntermediate, 0x18, 0x1A, .Execute, .Ground)
	set_range(.CsiIntermediate, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.CsiIntermediate, 0x1C, 0x1F, .Execute, .CsiIntermediate)
	set_range(.CsiIntermediate, 0x20, 0x2F, .Collect, .CsiIntermediate)
	set_range(.CsiIntermediate, 0x30, 0x3F, .None, .CsiIgnore)
	set_range(.CsiIntermediate, 0x40, 0x7E, .CsiDispatch, .Ground)
	set_range(.CsiIntermediate, 0x7F, 0x7F, .None, .CsiIntermediate)

	// CsiIgnore
	set_range(.CsiIgnore, 0x00, 0x17, .Execute, .CsiIgnore)
	set_range(.CsiIgnore, 0x18, 0x1A, .Execute, .Ground)
	set_range(.CsiIgnore, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.CsiIgnore, 0x1C, 0x1F, .Execute, .CsiIgnore)
	set_range(.CsiIgnore, 0x20, 0x3F, .None, .CsiIgnore)
	set_range(.CsiIgnore, 0x40, 0x7E, .None, .Ground)
	set_range(.CsiIgnore, 0x7F, 0x7F, .None, .CsiIgnore)

	// DcsEntry
	set_range(.DcsEntry, 0x18, 0x1A, .Execute, .Ground)
	set_range(.DcsEntry, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.DcsEntry, 0x20, 0x2F, .Collect, .DcsIntermediate)
	set_range(.DcsEntry, 0x30, 0x3B, .Param, .DcsParam)
	set_range(.DcsEntry, 0x3C, 0x3F, .Collect, .DcsParam)
	set_range(.DcsEntry, 0x40, 0x7E, .Hook, .DcsPassthrough)
	set_range(.DcsEntry, 0x7F, 0x7F, .None, .DcsEntry)

	// DcsParam
	set_range(.DcsParam, 0x18, 0x1A, .Execute, .Ground)
	set_range(.DcsParam, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.DcsParam, 0x20, 0x2F, .Collect, .DcsIntermediate)
	set_range(.DcsParam, 0x30, 0x3B, .Param, .DcsParam)
	set_range(.DcsParam, 0x3C, 0x3F, .Collect, .DcsIgnore)
	set_range(.DcsParam, 0x40, 0x7E, .Hook, .DcsPassthrough)
	set_range(.DcsParam, 0x7F, 0x7F, .None, .DcsParam)

	// DcsIntermediate
	set_range(.DcsIntermediate, 0x18, 0x1A, .Execute, .Ground)
	set_range(.DcsIntermediate, 0x1B, 0x1B, .Clear, .Escape)
	set_range(.DcsIntermediate, 0x20, 0x2F, .Collect, .DcsIntermediate)
	set_range(.DcsIntermediate, 0x30, 0x3F, .None, .DcsIgnore)
	set_range(.DcsIntermediate, 0x40, 0x7E, .Hook, .DcsPassthrough)
	set_range(.DcsIntermediate, 0x7F, 0x7F, .None, .DcsIntermediate)

	// DcsPassthrough (ESC and 0x9C are handled before the table lookup)
	set_range(.DcsPassthrough, 0x00, 0x17, .Put, .DcsPassthrough)
	set_range(.DcsPassthrough, 0x18, 0x1A, .Execute, .Ground)
	set_range(.DcsPassthrough, 0x1C, 0x1F, .Put, .DcsPassthrough)
	set_range(.DcsPassthrough, 0x20, 0x7E, .Put, .DcsPassthrough)
	set_range(.DcsPassthrough, 0x7F, 0x7F, .None, .DcsPassthrough)

	// DcsIgnore
	set_range(.DcsIgnore, 0x18, 0x1A, .Execute, .Ground)
	set_range(.DcsIgnore, 0x1B, 0x1B, .Clear, .Escape)

	// OscString (BEL ends the string; ESC and 0x9C handled before lookup)
	set_range(.OscString, 0x07, 0x07, .OscEnd, .Ground)
	set_range(.OscString, 0x20, 0x7F, .OscPut, .OscString)

	// SosPmApcString: ignored until ST.
	set_range(.SosPmApcString, 0x18, 0x1A, .Execute, .Ground)

	tables_ready = true
}

@(private = "file")
ensure_tables :: proc() {
	if !tables_ready {
		build_tables()
	}
}

// Tables are built once during package initialization so concurrent test
// threads and the main loop always see a complete table.
@(init)
init_parser_tables :: proc "contextless" () {
	build_tables()
}

// parser_init prepares Parser p to be fed bytes. The parser owns two small
// growable buffers for OSC and DCS payloads.
parser_init :: proc(p: ^Parser, emitter: Emitter) {
	ensure_tables()
	p.emitter = emitter
	p.state = .Ground
	p.priv = 0
	p.n_inter = 0
	p.n_params = 0
	p.esc_from_string = false
	p.u8_cp = 0
	p.u8_rem = 0
	p.u8_min = 0
	p.osc = make([dynamic]u8)
	p.dcs = make([dynamic]u8)
}

// parser_destroy frees parser buffers.
parser_destroy :: proc(p: ^Parser) {
	delete(p.osc)
	delete(p.dcs)
}

@(private = "file")
emit_print :: proc(p: ^Parser, cp: u32) {
	if p.emitter.print != nil {
		p.emitter.print(p.emitter.user, cp)
	}
}

@(private = "file")
collect_byte :: proc(p: ^Parser, b: u8) {
	// Private markers (? > < =) only count before parameters or
	// intermediates; everything else is an intermediate byte.
	if b >= 0x3C && b <= 0x3F && p.priv == 0 && p.n_inter == 0 {
		p.priv = b
		return
	}
	if p.n_inter < MAX_INTER {
		p.intermediates[p.n_inter] = b
		p.n_inter += 1
	}
}

@(private = "file")
param_byte :: proc(p: ^Parser, b: u8) {
	switch b {
	case '0' ..= '9':
		if p.n_params == 0 {
			p.n_params = 1
			p.params[0] = {}
		}
		cur := &p.params[p.n_params - 1]
		if cur.n == 0 {
			cur.vals[0] = 0
			cur.n = 1
		}
		vi := int(cur.n) - 1
		v := cur.vals[vi] * 10 + i32(b - '0')
		if v > 65535 {
			v = 65535
		}
		cur.vals[vi] = v
	case ';':
		if p.n_params == 0 {
			p.n_params = 1
			p.params[0] = {}
		}
		if p.n_params < MAX_PARAMS {
			p.params[p.n_params] = {}
			p.n_params += 1
		}
	case ':':
		if p.n_params == 0 {
			p.n_params = 1
			p.params[0] = {}
		}
		cur := &p.params[p.n_params - 1]
		if cur.n == 0 {
			cur.n = 1
		}
		if int(cur.n) < MAX_SUB {
			cur.vals[cur.n] = 0
			cur.n += 1
		}
	}
}

@(private = "file")
do_action :: proc(p: ^Parser, action: Action, b: u8) {
	switch action {
	case .None:
	case .Print:
		emit_print(p, u32(b))
	case .Execute:
		if p.emitter.execute != nil {
			p.emitter.execute(p.emitter.user, b)
		}
	case .Clear:
		p.n_inter = 0
		p.n_params = 0
		p.priv = 0
	case .Collect:
		collect_byte(p, b)
	case .Param:
		param_byte(p, b)
	case .EscDispatch:
		if p.emitter.esc != nil {
			p.emitter.esc(p.emitter.user, p.intermediates[:p.n_inter], b)
		}
	case .CsiDispatch:
		if p.emitter.csi != nil {
			p.emitter.csi(p.emitter.user, p.priv, p.params[:p.n_params], p.intermediates[:p.n_inter], b)
		}
	case .OscStart:
		clear(&p.osc)
		p.osc_overflow = false
	case .OscPut:
		if len(p.osc) < OSC_MAX {
			append(&p.osc, b)
		} else {
			p.osc_overflow = true
		}
	case .OscEnd:
		if p.osc_overflow {
			p.malformed += 1
		}
		if p.emitter.osc != nil {
			p.emitter.osc(p.emitter.user, p.osc[:])
		}
	case .Hook:
		clear(&p.dcs)
		if p.emitter.dcs_hook != nil {
			p.emitter.dcs_hook(p.emitter.user, p.priv, p.params[:p.n_params], p.intermediates[:p.n_inter], b)
		}
	case .Put:
		if len(p.dcs) < DCS_MAX {
			append(&p.dcs, b)
		}
	case .Unhook:
		if p.emitter.dcs_unhook != nil {
			p.emitter.dcs_unhook(p.emitter.user)
		}
	}
}

@(private = "file")
parser_byte :: proc(p: ^Parser, b: u8) {
	// String sequences end on ESC \ or 8 bit ST. ESC starts a fresh escape
	// sequence; a following '\' is consumed as the ST terminator.
	if p.state == .OscString && b == 0x1B {
		do_action(p, .OscEnd, b)
		p.state = .Escape
		p.esc_from_string = true
		return
	}
	if p.state == .OscString && b == 0x9C {
		do_action(p, .OscEnd, b)
		p.state = .Ground
		return
	}
	if p.state == .DcsPassthrough && b == 0x1B {
		do_action(p, .Unhook, b)
		p.state = .Escape
		p.esc_from_string = true
		return
	}
	if p.state == .DcsPassthrough && b == 0x9C {
		do_action(p, .Unhook, b)
		p.state = .Ground
		return
	}
	if p.state == .SosPmApcString && b == 0x1B {
		p.state = .Escape
		p.esc_from_string = true
		return
	}
	if p.state == .SosPmApcString && b == 0x9C {
		p.state = .Ground
		return
	}
	if p.esc_from_string {
		if p.state == .Escape && b == '\\' {
			p.state = .Ground
			p.esc_from_string = false
			return
		}
		p.esc_from_string = false
	}
	if b >= 0x80 {
		// Stray high bytes inside a control sequence are ignored.
		p.malformed += 1
		return
	}
	tr := trans[p.state][b]
	do_action(p, tr.action, b)
	p.state = tr.next
}

@(private = "file")
ground_codepoint :: proc(p: ^Parser, cp: u32) {
	switch cp {
	case 0x9B: // 8 bit CSI
		do_action(p, .Clear, 0)
		p.state = .CsiEntry
	case 0x9D: // 8 bit OSC
		do_action(p, .OscStart, 0)
		p.state = .OscString
	case 0x90: // 8 bit DCS
		do_action(p, .Clear, 0)
		p.state = .DcsEntry
	case 0x98, 0x9E, 0x9F: // SOS, PM, APC
		do_action(p, .Clear, 0)
		p.state = .SosPmApcString
	case 0x9C: // stray ST
	case 0x80 ..= 0x9F:
		do_action(p, .Execute, u8(cp))
	case:
		emit_print(p, cp)
	}
}

// parser_feed consumes raw bytes. UTF-8 sequences are decoded in Ground state
// and re-assembled across feed calls, so split reads work correctly.
parser_feed :: proc(p: ^Parser, data: []u8) {
	for b in data {
		if p.state != .Ground {
			parser_byte(p, b)
			continue
		}
		if b < 0x80 {
			if p.u8_rem > 0 {
				p.u8_rem = 0
				emit_print(p, 0xFFFD)
			}
			parser_byte(p, b)
		} else if (b & 0xC0) == 0x80 {
			if p.u8_rem == 0 {
				emit_print(p, 0xFFFD)
				p.malformed += 1
				continue
			}
			p.u8_cp = (p.u8_cp << 6) | u32(b & 0x3F)
			p.u8_rem -= 1
			if p.u8_rem == 0 {
				cp := p.u8_cp
				if cp < p.u8_min || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
					p.malformed += 1
					emit_print(p, 0xFFFD)
				} else {
					ground_codepoint(p, cp)
				}
			}
		} else {
			if p.u8_rem > 0 {
				p.u8_rem = 0
				p.malformed += 1
				emit_print(p, 0xFFFD)
			}
			if (b & 0xE0) == 0xC0 {
				p.u8_cp = u32(b & 0x1F)
				p.u8_rem = 1
				p.u8_min = 0x80
			} else if (b & 0xF0) == 0xE0 {
				p.u8_cp = u32(b & 0x0F)
				p.u8_rem = 2
				p.u8_min = 0x800
			} else if (b & 0xF8) == 0xF0 {
				p.u8_cp = u32(b & 0x07)
				p.u8_rem = 3
				p.u8_min = 0x10000
			} else {
				p.malformed += 1
				emit_print(p, 0xFFFD)
			}
		}
	}
}

// parser_reset returns the parser to Ground and clears partial state. Used by
// full terminal reset (RIS) and after daemon snapshot replacement.
parser_reset :: proc(p: ^Parser) {
	p.state = .Ground
	p.priv = 0
	p.n_inter = 0
	p.n_params = 0
	p.esc_from_string = false
	p.u8_cp = 0
	p.u8_rem = 0
	p.u8_min = 0
	clear(&p.osc)
	clear(&p.dcs)
}
