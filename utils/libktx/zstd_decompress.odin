package libktx

import "base:runtime"

/*
Pure-Odin zstd frame decoder sufficient for KTX2 supercompressed levels.
*/

/* Errors reported by the zstd decoder, mapped to KTX error codes by the caller. */
Zstd_Error :: enum u32 {
    None,
    Dst_Too_Small,
    Checksum_Wrong,
    Out_Of_Memory,
    Malformed,
}

/* Little-endian magic number at the start of every zstd frame. */
@(private)
ZSTD_MAGIC :: u32(0xFD2FB528)
/* Largest compressed block size zstd permits. */
@(private)
ZSTD_MAX_BLOCK_SIZE :: u64(131072)
/* Maximum Huffman code length zstd allows. */
@(private)
ZSTD_MAX_HUFFMAN_BITS :: u32(11)
/* Maximum FSE table log value zstd allows. */
@(private)
ZSTD_MAX_FSE_TABLE_LOG :: u32(9)
/* Maximum number of literal symbols in a block. */
@(private)
ZSTD_MAX_LITERAL_SYMBOLS :: u32(255)

/* Reverse bit reader for zstd's backwards-read bitstreams. */
@(private)
Zstd_Reverse_Bits :: struct {
    data:      []u8,
    remaining: u32,
}

/* Forward bit reader for FSE table descriptions. */
@(private)
Zstd_Forward_Bits :: struct {
    data: []u8,
    pos:  u32,
}

/* One decoded FSE state table entry. */
@(private)
FSE_Entry :: struct {
    symbol:   u16,
    num_bits: u8,
    baseline: u16,
}

/* FSE state table shared by literals lengths, offsets and match lengths. */
@(private)
FSE_Table :: struct {
    table_log: u32,
    rows:      [512]FSE_Entry,
}

/* Current state decoding a sequence symbol. */
@(private)
FSE_State :: struct {
    table: ^FSE_Table,
    index: u32,
}

/* One symbol or subtable entry in a Huffman decode table. */
@(private)
Huffman_Entry :: struct {
    symbol:   u8,
    num_bits: u8,
}

/* Huffman decode table for block literals. */
@(private)
Huffman_Table :: struct {
    max_bits: u32,
    rows:     [2048]Huffman_Entry,
}

/* Working state for decoding one zstd frame. */
@(private)
Zstd_Frame_State :: struct {
    huf:                  Huffman_Table,
    huf_valid:            bool,
    ll_table:             FSE_Table,
    of_table:             FSE_Table,
    ml_table:             FSE_Table,
    seq_tables_valid:     bool,
    repeat_offset:        [3]u64,
}

/* Reusable zstd decoder workspace. */
@(private = "package")
Zstd_Workspace :: struct {
    state:   Zstd_Frame_State,
    lit_buf: []u8,
}

/* Allocates the workspace's reusable literal buffer. */
@(private = "package")
zstd_workspace_init :: proc(ws: ^Zstd_Workspace, allocator := context.temp_allocator) {
    ws.lit_buf = make([]u8, int(ZSTD_MAX_BLOCK_SIZE), allocator)
}

/* Frees the workspace's reusable literal buffer. */
@(private = "package")
zstd_workspace_destroy :: proc(ws: ^Zstd_Workspace, allocator := context.temp_allocator) {
    if ws.lit_buf != nil {
        delete(ws.lit_buf, allocator)
        ws.lit_buf = nil
    }
}

/* Base values for literal-length sequence codes. */
@(private)
@(rodata)
LL_BASE := [36]u32{
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
    8192, 16384, 32768, 65536,
}

/* Extra-bit counts for literal-length sequence codes. */
@(private)
@(rodata)
LL_BITS := [36]u8{
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
    13, 14, 15, 16,
}

/* Base values for match-length sequence codes. */
@(private)
@(rodata)
ML_BASE := [53]u32{
    3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
    19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
    35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
    4099, 8195, 16387, 32771, 65539,
}

/* Extra-bit counts for match-length sequence codes. */
@(private)
@(rodata)
ML_BITS := [53]u8{
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
    12, 13, 14, 15, 16,
}

/* Default literal-length FSE distribution. */
@(private)
@(rodata)
LL_DEFAULT := [36]i16{
    4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
    -1, -1, -1, -1,
}

/* Default match-length FSE distribution. */
@(private)
@(rodata)
ML_DEFAULT := [53]i16{
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
    -1, -1, -1, -1, -1,
}

/* Default offset FSE distribution. */
@(private)
@(rodata)
OF_DEFAULT := [29]i16{
    1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
}

/* Returns the index of the highest set bit in a 32-bit value. */
@(private)
zstd_highbit32 :: proc(value: u32) -> u32 {
    result: u32 = 0
    v := value
    for v > 1 {
        v >>= 1
        result += 1
    }
    return result
}

/* Reads a little-endian 16-bit integer from the start of a slice. */
@(private)
read_u16_le :: proc(data: []u8) -> u16 {
    if len(data) < 2 {
        return 0
    }
    return u16(data[0]) | u16(data[1]) << 8
}

/* Reads a little-endian 24-bit integer from the start of a slice. */
@(private)
read_u24_le :: proc(data: []u8) -> u32 {
    if len(data) < 3 {
        return 0
    }
    return u32(data[0]) | u32(data[1]) << 8 | u32(data[2]) << 16
}

/* Masks a value to the lowest `n` bits. */
@(private)
mask_bits :: proc(n: u32) -> u32 {
    if n >= 32 {
        return max(u32)
    }
    return (u32(1) << n) - 1
}

/*
Extracts n bits starting at global bit position start (bit 0 is the LSB of
data[0], matching zstd's forward bit layout).
*/
@(private)
extract_bits_at :: proc(data: []u8, start: u32, n: u32) -> u32 {
    if n == 0 {
        return 0
    }
    byte_index := int(start >> 3)
    shift := start & 7
    acc: u64 = 0
    for k in 0 ..< 8 {
        idx := byte_index + k
        if idx < len(data) {
            acc |= u64(data[idx]) << (8 * u32(k))
        }
    }
    return u32(acc >> shift) & mask_bits(n)
}

/* Initializes a reverse bit reader, skipping the final marker bit and padding. */
@(private)
zstd_reverse_init :: proc(data: []u8) -> (rb: Zstd_Reverse_Bits, ok: bool) {
    if len(data) == 0 {
        return rb, false
    }
    last := data[len(data) - 1]
    if last == 0 {
        return rb, false
    }
    bits_in_last := zstd_highbit32(u32(last))
    rb.data = data
    rb.remaining = u32((len(data) - 1) * 8) + bits_in_last
    return rb, true
}

/*
Peeks n bits from the end of the stream. Bits before the stream start are
treated as zero and end up in the low positions of the result.
*/
@(private)
zstd_reverse_look :: proc(rb: ^Zstd_Reverse_Bits, n: u32) -> u32 {
    if n == 0 {
        return 0
    }
    if rb.remaining >= n {
        start := rb.remaining - n
        return extract_bits_at(rb.data, start, n)
    }
    low := extract_bits_at(rb.data, 0, rb.remaining)
    return low << (n - rb.remaining)
}

/* Consumes n bits from the end of the stream. */
@(private)
zstd_reverse_skip :: proc(rb: ^Zstd_Reverse_Bits, n: u32) -> bool {
    if n > rb.remaining {
        return false
    }
    rb.remaining -= n
    return true
}

/* Reads n bits from the end of the stream. */
@(private)
zstd_reverse_read :: proc(rb: ^Zstd_Reverse_Bits, n: u32) -> (value: u32, ok: bool) {
    if n > rb.remaining {
        return 0, false
    }
    start := rb.remaining - n
    value = extract_bits_at(rb.data, start, n)
    rb.remaining = start
    return value, true
}

/* Peeks n bits from a forward little-endian bitstream. */
@(private)
zstd_forward_peek :: proc(fb: ^Zstd_Forward_Bits, n: u32) -> u32 {
    if n == 0 {
        return 0
    }
    result: u32 = 0
    for i in 0 ..< n {
        p := fb.pos + i
        byte_index := int(p >> 3)
        if byte_index < len(fb.data) {
            bit := (fb.data[byte_index] >> u8(p & 7)) & 1
            result |= u32(bit) << i
        }
    }
    return result
}

/* Skips bits in a forward FSE bit reader. */
@(private)
zstd_forward_skip :: proc(fb: ^Zstd_Forward_Bits, n: u32) {
    fb.pos += n
}

/* Reads the FSE probability distribution header. */
@(private)
fse_read_ncount :: proc(
    norm: []i16,
    allowed_max_symbol: u32,
    max_table_log: u32,
    data: []u8,
) -> (consumed: int, max_symbol: u32, table_log: u32, ok: bool) {
    if len(data) == 0 {
        return 0, 0, 0, false
    }
    for i in 0 ..< len(norm) {
        norm[i] = 0
    }

    fb := Zstd_Forward_Bits{data = data, pos = 0}
    table_log = zstd_forward_peek(&fb, 4) + 5
    zstd_forward_skip(&fb, 4)
    if table_log > max_table_log || table_log > ZSTD_MAX_FSE_TABLE_LOG {
        return 0, 0, 0, false
    }

    remaining: i32 = i32(u32(1) << table_log) + 1
    threshold: u32 = u32(1) << table_log
    nb_bits: u32 = table_log + 1
    charnum: u32 = 0
    previous_zero := false

    for remaining > 1 && charnum <= allowed_max_symbol {
        if previous_zero {
            total_zeros: u32 = 0
            for {
                v := zstd_forward_peek(&fb, 2)
                zstd_forward_skip(&fb, 2)
                total_zeros += v
                if v != 3 {
                    break
                }
                if fb.pos > u32(len(data)) * 8 {
                    return 0, 0, 0, false
                }
            }
            if charnum + total_zeros > allowed_max_symbol + 1 {
                return 0, 0, 0, false
            }
            for _ in 0 ..< total_zeros {
                norm[charnum] = 0
                charnum += 1
            }
            previous_zero = false
        }
        if charnum > allowed_max_symbol {
            return 0, 0, 0, false
        }

        max_value := i32(2 * threshold - 1) - remaining
        low := zstd_forward_peek(&fb, nb_bits - 1)
        value: i32
        if i32(low) < max_value {
            value = i32(low)
            zstd_forward_skip(&fb, nb_bits - 1)
        } else {
            full := i32(zstd_forward_peek(&fb, nb_bits))
            zstd_forward_skip(&fb, nb_bits)
            if full >= i32(threshold) {
                full -= max_value
            }
            value = full
        }
        if value < 0 || value > remaining {
            return 0, 0, 0, false
        }

        count := value - 1
        norm[charnum] = i16(count)
        charnum += 1
        if count < 0 {
            remaining -= -count
        } else {
            remaining -= count
        }
        previous_zero = count == 0

        for remaining < i32(threshold) {
            nb_bits -= 1
            threshold >>= 1
        }
        if fb.pos > u32(len(data)) * 8 {
            return 0, 0, 0, false
        }
    }

    if remaining != 1 || charnum == 0 {
        return 0, 0, 0, false
    }
    consumed = int((fb.pos + 7) / 8)
    if consumed > len(data) {
        return 0, 0, 0, false
    }
    max_symbol = charnum - 1
    return consumed, max_symbol, table_log, true
}

/* Builds an FSE decoding table from normalized symbol probabilities. */
@(private)
fse_build_table :: proc(
    table: ^FSE_Table,
    norm: []i16,
    max_symbol: u32,
    table_log: u32,
) -> bool {
    if table_log > ZSTD_MAX_FSE_TABLE_LOG || max_symbol >= u32(len(norm)) || max_symbol > 63 {
        return false
    }
    table_size := u32(1) << table_log
    table_mask := table_size - 1
    step := (table_size >> 1) + (table_size >> 3) + 3

    symbol_next: [64]u16
    high_threshold: i32 = i32(table_size) - 1

    for s in 0 ..= max_symbol {
        n := norm[s]
        if n == -1 {
            if high_threshold < 0 {
                return false
            }
            table.rows[high_threshold].symbol = u16(s)
            high_threshold -= 1
            symbol_next[s] = 1
        } else if n >= 0 {
            symbol_next[s] = u16(n)
        } else {
            return false
        }
    }

    position: u32 = 0
    for s in 0 ..= max_symbol {
        n := norm[s]
        if n <= 0 {
            continue
        }
        for _ in 0 ..< n {
            table.rows[position].symbol = u16(s)
            position = (position + step) & table_mask
            guard: u32 = 0
            for position > u32(high_threshold) {
                position = (position + step) & table_mask
                guard += 1
                if guard > table_size {
                    return false
                }
            }
        }
    }
    if position != 0 {
        return false
    }

    table.table_log = table_log
    for u in 0 ..< table_size {
        symbol := table.rows[u].symbol
        next_state := u32(symbol_next[symbol])
        symbol_next[symbol] += 1
        nb := table_log - zstd_highbit32(next_state)
        baseline := (next_state << nb) - table_size
        table.rows[u].num_bits = u8(nb)
        table.rows[u].baseline = u16(baseline)
    }
    return true
}

/* Builds an RLE-mode FSE table that always emits symbol. */
@(private)
fse_init_rle :: proc(table: ^FSE_Table, symbol: u16) {
    table.table_log = 0
    table.rows[0] = FSE_Entry{symbol = symbol, num_bits = 0, baseline = 0}
}

/* Initializes an FSE decoding state from the bitstream. */
@(private)
fse_state_init :: proc(state: ^FSE_State, table: ^FSE_Table, rb: ^Zstd_Reverse_Bits) -> bool {
    state.table = table
    if table.table_log == 0 {
        state.index = 0
        return true
    }
    value, ok := zstd_reverse_read(rb, table.table_log)
    if !ok {
        return false
    }
    state.index = value
    return value < (u32(1) << table.table_log)
}

/* Advances an FSE state using the current row's transition. */
@(private)
fse_state_update :: proc(state: ^FSE_State, row: FSE_Entry, rb: ^Zstd_Reverse_Bits) -> bool {
    if row.num_bits == 0 {
        state.index = u32(row.baseline)
        return true
    }
    value, ok := zstd_reverse_read(rb, u32(row.num_bits))
    if !ok {
        return false
    }
    state.index = u32(row.baseline) + value
    table_size := u32(1) << state.table.table_log
    return state.table.table_log == 0 || state.index < table_size
}

/* Builds the Huffman decoding lookup table from symbol weights. */
@(private)
huf_build_table :: proc(table: ^Huffman_Table, weights: []u8, max_bits: u32) -> bool {
    if max_bits == 0 || max_bits > ZSTD_MAX_HUFFMAN_BITS || len(weights) > 256 {
        return false
    }
    table_size := u32(1) << max_bits
    rank1: u32 = 0
    for sym in 0 ..< len(weights) {
        w := weights[sym]
        if u32(w) > max_bits {
            return false
        }
        if w == 1 {
            rank1 += 1
        }
    }
    if rank1 < 2 || (rank1 & 1) != 0 {
        return false
    }

    table.max_bits = max_bits
    pos: u32 = 0
    for w in 1 ..= max_bits {
        length := u32(1) << (w - 1)
        nb_bits := u8(max_bits + 1 - w)
        for sym in 0 ..< len(weights) {
            if u32(weights[sym]) != w {
                continue
            }
            if pos + length > table_size {
                return false
            }
            for j in 0 ..< length {
                table.rows[pos + j] = Huffman_Entry{symbol = u8(sym), num_bits = nb_bits}
            }
            pos += length
        }
    }
    return pos == table_size
}

/* Reads a Huffman tree description and builds the decoding table. */
@(private)
huf_read_table :: proc(table: ^Huffman_Table, src: []u8) -> (consumed: int, ok: bool) {
    if len(src) < 1 {
        return 0, false
    }

    weights: [256]u8
    num_weights: u32 = 0
    header := src[0]

    if header >= 128 {
        num_weights = u32(header) - 127
        bytes_needed := (num_weights + 1) / 2
        if 1 + int(bytes_needed) > len(src) {
            return 0, false
        }
        for i in 0 ..< num_weights {
            b := src[1 + int(i / 2)]
            if i % 2 == 0 {
                weights[i] = b >> 4
            } else {
                weights[i] = b & 0x0F
            }
        }
        consumed = 1 + int(bytes_needed)
    } else {
        compressed_length := int(header)
        if compressed_length == 0 || 1 + compressed_length > len(src) {
            return 0, false
        }
        payload := src[1:1 + compressed_length]
        norm: [12]i16
        nc, max_symbol, table_log, ncount_ok :=
            fse_read_ncount(norm[:], 11, 6, payload)
        if !ncount_ok || nc >= len(payload) {
            return 0, false
        }
        ftable: FSE_Table
        if !fse_build_table(&ftable, norm[:max_symbol + 1], max_symbol, table_log) {
            return 0, false
        }
        rb, init_ok := zstd_reverse_init(payload[nc:])
        if !init_ok || rb.remaining < 2 * table_log {
            return 0, false
        }
        s1_val, s1_ok := zstd_reverse_read(&rb, table_log)
        s2_val, s2_ok := zstd_reverse_read(&rb, table_log)
        if !s1_ok || !s2_ok {
            return 0, false
        }
        s1 := s1_val
        s2 := s2_val

        for {
            if num_weights >= 255 {
                return 0, false
            }
            row1 := ftable.rows[s1]
            if row1.symbol > 11 {
                return 0, false
            }
            weights[num_weights] = u8(row1.symbol)
            num_weights += 1
            nb1 := u32(row1.num_bits)
            if nb1 > rb.remaining {
                if num_weights >= 255 {
                    return 0, false
                }
                row2 := ftable.rows[s2]
                if row2.symbol > 11 {
                    return 0, false
                }
                weights[num_weights] = u8(row2.symbol)
                num_weights += 1
                break
            }
            bits1, bits1_ok := zstd_reverse_read(&rb, nb1)
            if !bits1_ok {
                return 0, false
            }
            s1 = u32(row1.baseline) + bits1
            table_size := u32(1) << table_log
            if s1 >= table_size {
                return 0, false
            }

            if num_weights >= 255 {
                return 0, false
            }
            row2 := ftable.rows[s2]
            if row2.symbol > 11 {
                return 0, false
            }
            weights[num_weights] = u8(row2.symbol)
            num_weights += 1
            nb2 := u32(row2.num_bits)
            if nb2 > rb.remaining {
                if num_weights >= 255 {
                    return 0, false
                }
                row1b := ftable.rows[s1]
                if row1b.symbol > 11 {
                    return 0, false
                }
                weights[num_weights] = u8(row1b.symbol)
                num_weights += 1
                break
            }
            bits2, bits2_ok := zstd_reverse_read(&rb, nb2)
            if !bits2_ok {
                return 0, false
            }
            s2 = u32(row2.baseline) + bits2
            if s2 >= table_size {
                return 0, false
            }
        }
        consumed = 1 + compressed_length
    }

    if num_weights == 0 || num_weights > 255 {
        return 0, false
    }

    weight_total: u32 = 0
    for i in 0 ..< num_weights {
        w := weights[i]
        if u32(w) > ZSTD_MAX_HUFFMAN_BITS {
            return 0, false
        }
        if w > 0 {
            weight_total += u32(1) << (w - 1)
        }
    }
    if weight_total == 0 {
        return 0, false
    }

    table_log := zstd_highbit32(weight_total) + 1
    if table_log > ZSTD_MAX_HUFFMAN_BITS {
        return 0, false
    }
    total := u32(1) << table_log
    if weight_total > total {
        return 0, false
    }
    rest := total - weight_total
    if rest == 0 || (rest & (rest - 1)) != 0 {
        return 0, false
    }
    last_weight := zstd_highbit32(rest) + 1
    if last_weight > ZSTD_MAX_HUFFMAN_BITS {
        return 0, false
    }
    weights[num_weights] = u8(last_weight)
    num_weights += 1

    if !huf_build_table(table, weights[:num_weights], table_log) {
        return 0, false
    }
    return consumed, true
}

/* Decodes one Huffman-coded stream into dst, requiring exact bit consumption. */
@(private)
huf_decode_stream :: proc(table: ^Huffman_Table, stream: []u8, dst: []u8) -> bool {
    rb, init_ok := zstd_reverse_init(stream)
    if !init_ok {
        return false
    }
    for i in 0 ..< len(dst) {
        if rb.remaining == 0 {
            return false
        }
        val := zstd_reverse_look(&rb, table.max_bits)
        row := table.rows[val]
        if row.num_bits == 0 {
            return false
        }
        if !zstd_reverse_skip(&rb, u32(row.num_bits)) {
            return false
        }
        dst[i] = row.symbol
    }
    return rb.remaining == 0
}

/* Decodes the literals section of a compressed block into lit_buf. */
@(private)
decode_literals :: proc(
    src: []u8,
    lit_buf: []u8,
    state: ^Zstd_Frame_State,
) -> (consumed: int, lit_size: u32, err: Zstd_Error) {
    if len(src) < 1 {
        return 0, 0, .Malformed
    }
    lit_type := src[0] & 3
    size_format := (src[0] >> 2) & 3

    switch lit_type {
    case 0, 1: // Raw or RLE literals.
        lh_size: int
        switch size_format {
        case 0, 2:
            lh_size = 1
            lit_size = u32(src[0]) >> 3
        case 1:
            if len(src) < 2 {
                return 0, 0, .Malformed
            }
            lh_size = 2
            lit_size = u32(read_u16_le(src[0:2])) >> 4
        case 3:
            if len(src) < 3 {
                return 0, 0, .Malformed
            }
            lh_size = 3
            lit_size = read_u24_le(src[0:3]) >> 4
        }
        if u64(lit_size) > u64(len(lit_buf)) {
            return 0, 0, .Malformed
        }
        if lit_type == 0 {
            if lh_size + int(lit_size) > len(src) {
                return 0, 0, .Malformed
            }
            copy(lit_buf[:lit_size], src[lh_size:lh_size + int(lit_size)])
            return lh_size + int(lit_size), lit_size, .None
        }
        if lh_size + 1 > len(src) {
            return 0, 0, .Malformed
        }
        value := src[lh_size]
        for i in 0 ..< int(lit_size) {
            lit_buf[i] = value
        }
        return lh_size + 1, lit_size, .None

    case 2, 3: // Compressed or treeless literals.
        if len(src) < 5 {
            return 0, 0, .Malformed
        }
        lhc := read_u32_le(src[0:4])
        lh_size: int
        single_stream := false
        lit_c_size: u32

        switch size_format {
        case 0, 1:
            single_stream = size_format == 0
            lh_size = 3
            lit_size = (lhc >> 4) & 0x3FF
            lit_c_size = (lhc >> 14) & 0x3FF
        case 2:
            lh_size = 4
            lit_size = (lhc >> 4) & 0x3FFF
            lit_c_size = lhc >> 18
        case 3:
            lh_size = 5
            lit_size = (lhc >> 4) & 0x3FFFF
            lit_c_size = (lhc >> 22) + (u32(src[4]) << 10)
        }

        if !single_stream && lit_size < 6 {
            return 0, 0, .Malformed
        }
        if u64(lit_c_size) + u64(lh_size) > u64(len(src)) {
            return 0, 0, .Malformed
        }
        if u64(lit_size) > u64(len(lit_buf)) {
            return 0, 0, .Malformed
        }

        stream_data := src[lh_size:lh_size + int(lit_c_size)]
        huff_data := stream_data

        if lit_type == 2 {
            hsize, hok := huf_read_table(&state.huf, stream_data)
            if !hok {
                return 0, 0, .Malformed
            }
            state.huf_valid = true
            huff_data = stream_data[hsize:]
        } else {
            if !state.huf_valid {
                return 0, 0, .Malformed
            }
        }

        if single_stream {
            if !huf_decode_stream(&state.huf, huff_data, lit_buf[:lit_size]) {
                return 0, 0, .Malformed
            }
        } else {
            if len(huff_data) < 6 + 1 {
                return 0, 0, .Malformed
            }
            s1 := int(read_u16_le(huff_data[0:2]))
            s2 := int(read_u16_le(huff_data[2:4]))
            s3 := int(read_u16_le(huff_data[4:6]))
            total_streams := len(huff_data) - 6
            if s1 + s2 + s3 + 1 > total_streams {
                return 0, 0, .Malformed
            }
            s4 := total_streams - s1 - s2 - s3
            if s1 < 1 || s2 < 1 || s3 < 1 || s4 < 1 {
                return 0, 0, .Malformed
            }

            segment_size := (lit_size + 3) / 4
            if 3 * segment_size > lit_size {
                return 0, 0, .Malformed
            }
            last_size := lit_size - 3 * segment_size

            stream_pos := 6
            out_pos := 0
            sizes := [4]int{s1, s2, s3, s4}
            for i in 0 ..< 4 {
                stream_len := sizes[i]
                if stream_pos + stream_len > len(huff_data) {
                    return 0, 0, .Malformed
                }
                seg_size := segment_size
                if i == 3 {
                    seg_size = last_size
                }
                stream := huff_data[stream_pos:stream_pos + stream_len]
                if !huf_decode_stream(&state.huf, stream, lit_buf[out_pos:out_pos + int(seg_size)]) {
                    return 0, 0, .Malformed
                }
                stream_pos += stream_len
                out_pos += int(seg_size)
            }
            if stream_pos != len(huff_data) || out_pos != int(lit_size) {
                return 0, 0, .Malformed
            }
        }
        return lh_size + int(lit_c_size), lit_size, .None

    case:
        return 0, 0, .Malformed
    }
}

/* Builds one of the three sequence FSE tables according to its mode byte. */
@(private)
build_sequence_table :: proc(
    table: ^FSE_Table,
    mode: u32,
    max_symbol: u32,
    max_log: u32,
    default_norm: []i16,
    default_max_symbol: u32,
    default_log: u32,
    data: []u8,
    pos: ^int,
    tables_valid: bool,
) -> (ok: bool) {
    switch mode {
    case 0: // Predefined
        if !fse_build_table(table, default_norm, default_max_symbol, default_log) {
            return false
        }
    case 1: // RLE
        if pos^ >= len(data) {
            return false
        }
        symbol := u32(data[pos^])
        pos^ += 1
        if symbol > max_symbol {
            return false
        }
        fse_init_rle(table, u16(symbol))
    case 2: // FSE compressed
        norm: [64]i16
        nc, found_max, table_log, nc_ok :=
            fse_read_ncount(norm[:max_symbol + 1], max_symbol, max_log, data[pos^:])
        if !nc_ok || table_log > max_log {
            return false
        }
        pos^ += nc
        if !fse_build_table(table, norm[:found_max + 1], found_max, table_log) {
            return false
        }
    case 3: // Repeat
        if !tables_valid {
            return false
        }
    case:
        return false
    }
    return true
}

/* Returns the additional-bits count for an offset code. */
@(private)
offset_code_bits :: proc(code: u32) -> u32 {
    if code == 0 {
        return 0
    }
    if code == 1 {
        return 1
    }
    return code
}

/* Returns the base offset value for an offset code. */
@(private)
offset_code_base :: proc(code: u32) -> u64 {
    if code == 0 {
        return 0
    }
    if code == 1 {
        return 1
    }
    return (u64(1) << code) - 3
}

/* Decodes the sequences section and executes the sequences into dst. */
@(private)
decode_sequences :: proc(
    seq_data: []u8,
    state: ^Zstd_Frame_State,
    literals: []u8,
    dst: []u8,
    out_pos: ^int,
    window_size: u64,
) -> Zstd_Error {
    if len(seq_data) < 1 {
        return .Malformed
    }
    pos := 0
    nb_seq := u32(seq_data[pos])
    pos += 1
    if nb_seq > 0x7F {
        if nb_seq == 0xFF {
            if pos + 2 > len(seq_data) {
                return .Malformed
            }
            nb_seq = u32(read_u16_le(seq_data[pos:])) + 0x7F00
            pos += 2
        } else {
            if pos >= len(seq_data) {
                return .Malformed
            }
            nb_seq = ((nb_seq - 0x80) << 8) + u32(seq_data[pos])
            pos += 1
        }
    }

    if nb_seq == 0 {
        if pos != len(seq_data) {
            return .Malformed
        }
        if out_pos^ + len(literals) > len(dst) {
            return .Dst_Too_Small
        }
        copy(dst[out_pos^:out_pos^ + len(literals)], literals)
        out_pos^ += len(literals)
        return .None
    }

    if pos >= len(seq_data) {
        return .Malformed
    }
    modes := seq_data[pos]
    pos += 1
    if (modes & 3) != 0 {
        return .Malformed
    }
    ll_mode := u32(modes >> 6)
    of_mode := u32((modes >> 4) & 3)
    ml_mode := u32((modes >> 2) & 3)

    tables_valid := state.seq_tables_valid
    if !build_sequence_table(
        &state.ll_table, ll_mode, 35, 9,
        LL_DEFAULT[:], 35, 6,
        seq_data, &pos, tables_valid,
    ) {
        return .Malformed
    }
    if !build_sequence_table(
        &state.of_table, of_mode, 31, 8,
        OF_DEFAULT[:], 28, 5,
        seq_data, &pos, tables_valid,
    ) {
        return .Malformed
    }
    if !build_sequence_table(
        &state.ml_table, ml_mode, 52, 9,
        ML_DEFAULT[:], 52, 6,
        seq_data, &pos, tables_valid,
    ) {
        return .Malformed
    }
    state.seq_tables_valid = true

    if pos >= len(seq_data) {
        return .Malformed
    }
    rb, init_ok := zstd_reverse_init(seq_data[pos:])
    if !init_ok {
        return .Malformed
    }

    st_ll: FSE_State
    st_of: FSE_State
    st_ml: FSE_State
    if !fse_state_init(&st_ll, &state.ll_table, &rb) ||
       !fse_state_init(&st_of, &state.of_table, &rb) ||
       !fse_state_init(&st_ml, &state.ml_table, &rb) {
        return .Malformed
    }

    lit_pos := 0
    windows := window_size
    for seq_index in 0 ..< nb_seq {
        is_last := seq_index == nb_seq - 1
        ll_row := st_ll.table.rows[st_ll.index]
        of_row := st_of.table.rows[st_of.index]
        ml_row := st_ml.table.rows[st_ml.index]

        ll_code := u32(ll_row.symbol)
        of_code := u32(of_row.symbol)
        ml_code := u32(ml_row.symbol)
        if ll_code >= u32(len(LL_BASE)) || ml_code >= u32(len(ML_BASE)) || of_code > 31 {
            return .Malformed
        }

        of_bits := offset_code_bits(of_code)
        of_base := offset_code_base(of_code)
        ll0 := LL_BASE[ll_code] == 0
        offset: u64

        if of_bits > 1 {
            extra, read_ok := zstd_reverse_read(&rb, of_bits)
            if !read_ok {
                return .Malformed
            }
            offset = of_base + u64(extra)
            state.repeat_offset[2] = state.repeat_offset[1]
            state.repeat_offset[1] = state.repeat_offset[0]
            state.repeat_offset[0] = offset
        } else if of_bits == 0 {
            if ll0 {
                offset = state.repeat_offset[1]
                state.repeat_offset[1] = state.repeat_offset[0]
                state.repeat_offset[0] = offset
            } else {
                offset = state.repeat_offset[0]
            }
        } else {
            bit, read_ok := zstd_reverse_read(&rb, 1)
            if !read_ok {
                return .Malformed
            }
            offset_value := of_base + (ll0 ? 1 : 0) + u64(bit)
            temp: u64
            switch offset_value {
            case 1:
                temp = state.repeat_offset[1]
            case 2:
                temp = state.repeat_offset[2]
            case 3:
                if state.repeat_offset[0] <= 1 {
                    return .Malformed
                }
                temp = state.repeat_offset[0] - 1
            case:
                temp = state.repeat_offset[0]
            }
            if temp == 0 {
                return .Malformed
            }
            if offset_value == 1 {
                // Repeat-offset 2 becomes the most recent; repeat-offset 3 stays.
                state.repeat_offset[1] = state.repeat_offset[0]
                state.repeat_offset[0] = temp
            } else {
                state.repeat_offset[2] = state.repeat_offset[1]
                state.repeat_offset[1] = state.repeat_offset[0]
                state.repeat_offset[0] = temp
            }
            offset = temp
        }

        match_length := u64(ML_BASE[ml_code])
        ml_extra_bits := u32(ML_BITS[ml_code])
        if ml_extra_bits > 0 {
            extra, read_ok := zstd_reverse_read(&rb, ml_extra_bits)
            if !read_ok {
                return .Malformed
            }
            match_length += u64(extra)
        }

        literal_length := u64(LL_BASE[ll_code])
        ll_extra_bits := u32(LL_BITS[ll_code])
        if ll_extra_bits > 0 {
            extra, read_ok := zstd_reverse_read(&rb, ll_extra_bits)
            if !read_ok {
                return .Malformed
            }
            literal_length += u64(extra)
        }

        if literal_length > u64(len(literals) - lit_pos) {
            return .Malformed
        }
        if u64(out_pos^) + literal_length + match_length > u64(len(dst)) {
            return .Dst_Too_Small
        }
        if literal_length > 0 {
            copy(
                dst[out_pos^:out_pos^ + int(literal_length)],
                literals[lit_pos:lit_pos + int(literal_length)],
            )
            out_pos^ += int(literal_length)
            lit_pos += int(literal_length)
        }

        if offset == 0 || offset > u64(out_pos^) || offset > windows {
            return .Malformed
        }
        src_start := out_pos^ - int(offset)
        for i in 0 ..< int(match_length) {
            dst[out_pos^ + i] = dst[src_start + i]
        }
        out_pos^ += int(match_length)

        if !is_last {
            if !fse_state_update(&st_ll, ll_row, &rb) ||
               !fse_state_update(&st_ml, ml_row, &rb) ||
               !fse_state_update(&st_of, of_row, &rb) {
                return .Malformed
            }
        }
    }

    if rb.remaining != 0 {
        return .Malformed
    }

    remaining_literals := len(literals) - lit_pos
    if out_pos^ + remaining_literals > len(dst) {
        return .Dst_Too_Small
    }
    if remaining_literals > 0 {
        copy(dst[out_pos^:out_pos^ + remaining_literals], literals[lit_pos:])
        out_pos^ += remaining_literals
    }
    return .None
}

/* Decodes one zstd compressed block. */
@(private)
decode_compressed_block :: proc(
    block: []u8,
    state: ^Zstd_Frame_State,
    lit_buf: []u8,
    dst: []u8,
    out_pos: ^int,
    block_max_size: u64,
    window_size: u64,
) -> Zstd_Error {
    block_start := out_pos^
    lit_consumed, lit_size, err := decode_literals(block, lit_buf, state)
    if err != .None {
        return err
    }
    if lit_consumed > len(block) {
        return .Malformed
    }
    seq_data := block[lit_consumed:]
    seq_err := decode_sequences(seq_data, state, lit_buf[:lit_size], dst, out_pos, window_size)
    if seq_err != .None {
        return seq_err
    }
    if u64(out_pos^ - block_start) > block_max_size {
        return .Malformed
    }
    return .None
}

/* Decompresses one zstd frame using a caller-owned reusable workspace. */
@(private = "package")
zstd_decompress_frame_with_workspace :: proc(
    src: []u8,
    dst: []u8,
    ws: ^Zstd_Workspace,
) -> (written: int, err: Zstd_Error) {
    if len(src) < 4 {
        return 0, .Malformed
    }
    if read_u32_le(src[0:4]) != ZSTD_MAGIC {
        return 0, .Malformed
    }
    pos := 4

    if pos >= len(src) {
        return 0, .Malformed
    }
    descriptor := src[pos]
    pos += 1

    fcs_flag := descriptor >> 6
    single_segment := (descriptor & 0x20) != 0
    reserved := (descriptor & 0x08) != 0
    checksum_flag := (descriptor & 0x04) != 0
    dict_id_flag := descriptor & 3
    if reserved {
        return 0, .Malformed
    }

    window_size: u64
    if !single_segment {
        if pos >= len(src) {
            return 0, .Malformed
        }
        window_descriptor := src[pos]
        pos += 1
        exponent := window_descriptor >> 3
        mantissa := u64(window_descriptor & 7)
        window_log := 10 + u32(exponent)
        if window_log > 41 {
            return 0, .Malformed
        }
        window_base := u64(1) << window_log
        window_size = window_base + (window_base / 8) * mantissa
    }

    did_size := 0
    switch dict_id_flag {
    case 0:
        did_size = 0
    case 1:
        did_size = 1
    case 2:
        did_size = 2
    case 3:
        did_size = 4
    }
    if pos + did_size > len(src) {
        return 0, .Malformed
    }
    dict_id: u64 = 0
    for i in 0 ..< did_size {
        dict_id |= u64(src[pos + i]) << (8 * u32(i))
    }
    pos += did_size
    if dict_id != 0 {
        return 0, .Malformed
    }

    fcs_size := 0
    switch fcs_flag {
    case 0:
        fcs_size = single_segment ? 1 : 0
    case 1:
        fcs_size = 2
    case 2:
        fcs_size = 4
    case 3:
        fcs_size = 8
    }
    if pos + fcs_size > len(src) {
        return 0, .Malformed
    }
    frame_content_size: u64 = 0
    has_content_size := fcs_size > 0
    for i in 0 ..< fcs_size {
        frame_content_size |= u64(src[pos + i]) << (8 * u32(i))
    }
    pos += fcs_size
    if fcs_size == 2 {
        frame_content_size += 256
    }
    if fcs_size == 8 && frame_content_size >= u64(0xFFFFFFFFFFFFFFFE) {
        return 0, .Malformed
    }
    if single_segment {
        if !has_content_size {
            return 0, .Malformed
        }
        window_size = frame_content_size
    }
    if has_content_size && frame_content_size > u64(len(dst)) {
        return 0, .Dst_Too_Small
    }

    block_max_size := window_size < ZSTD_MAX_BLOCK_SIZE ? window_size : ZSTD_MAX_BLOCK_SIZE
    if block_max_size > u64(131072) {
        block_max_size = 131072
    }
    if ws == nil || len(ws.lit_buf) < int(block_max_size) {
        return 0, .Out_Of_Memory
    }
    lit_buf := ws.lit_buf[:int(block_max_size)]

    state := &ws.state
    state.huf_valid = false
    state.seq_tables_valid = false
    state.repeat_offset = [3]u64{1, 4, 8}
    out_pos := 0

    last_block := false
    for !last_block {
        if pos + 3 > len(src) {
            return 0, .Malformed
        }
        header := u32(src[pos]) | u32(src[pos + 1]) << 8 | u32(src[pos + 2]) << 16
        pos += 3
        last_block = (header & 1) != 0
        block_type := (header >> 1) & 3
        block_size := header >> 3

        if u64(block_size) > block_max_size {
            return 0, .Malformed
        }

        switch block_type {
        case 0: // Raw
            if pos + int(block_size) > len(src) {
                return 0, .Malformed
            }
            if out_pos + int(block_size) > len(dst) {
                return 0, .Dst_Too_Small
            }
            copy(dst[out_pos:out_pos + int(block_size)], src[pos:pos + int(block_size)])
            out_pos += int(block_size)
            pos += int(block_size)

        case 1: // RLE
            if pos >= len(src) {
                return 0, .Malformed
            }
            if out_pos + int(block_size) > len(dst) {
                return 0, .Dst_Too_Small
            }
            value := src[pos]
            pos += 1
            for i in 0 ..< int(block_size) {
                dst[out_pos + i] = value
            }
            out_pos += int(block_size)

        case 2: // Compressed
            if pos + int(block_size) > len(src) {
                return 0, .Malformed
            }
            block := src[pos:pos + int(block_size)]
            pos += int(block_size)
            block_err := decode_compressed_block(
                block, state, lit_buf, dst, &out_pos, block_max_size, window_size,
            )
            if block_err != .None {
                return 0, block_err
            }

        case 3:
            return 0, .Malformed
        }
    }

    if checksum_flag {
        if pos + 4 > len(src) {
            return 0, .Malformed
        }
        expected := read_u32_le(src[pos:])
        pos += 4
        actual := u32(xxh64(dst[:out_pos]) & 0xFFFFFFFF)
        if actual != expected {
            return 0, .Checksum_Wrong
        }
    }

    if pos != len(src) {
        return 0, .Malformed
    }
    if has_content_size && u64(out_pos) != frame_content_size {
        return 0, .Malformed
    }
    return out_pos, .None
}

/* Decompresses a single zstd frame from src into dst. */
zstd_decompress_frame :: proc(
    src: []u8,
    dst: []u8,
    allocator := context.allocator,
) -> (written: int, err: Zstd_Error) {
    ta := context.temp_allocator
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == ta || context.allocator == ta)

    workspace: Zstd_Workspace
    zstd_workspace_init(&workspace, ta)
    return zstd_decompress_frame_with_workspace(src, dst, &workspace)
}
