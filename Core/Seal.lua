select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Seal.lua" -- stamp
-- Seal.lua
-- Layer: infrastructure. The guild master's seal: a signature on his settings pushes, so an officer can carry a push
-- to a member who was never online with the guild master, and the member's GuildKeeper can tell the push is his and
-- unchanged. An officer can relay a sealed push but cannot alter one or make a new one: only the guild master's
-- computer holds the private half of the key.
--
-- WHY OUR OWN. The game gives an addon no cryptography at all, so the seal is built here from plain arithmetic:
-- SHA-256 to boil a message down to 32 bytes, and RSA-1024 to sign those bytes. Signing is rare (the guild master
-- changes a setting) and slow (about a second or two in the game); checking is on every member's computer and fast
-- (the public exponent is 65537, seventeen multiplications).
--
-- THE NUMBERS. The game runs Lua 5.1: every number is a double, exact only below 2^53. A big number here is an array
-- of 24-bit pieces ("limbs"), least significant first, so the product of two limbs (under 2^48) plus a carry still
-- fits. Multiplication modulo n is Montgomery's (the CIOS form: multiply and reduce limb by limb, carrying at every
-- step), so the slow part never needs long division.
--
-- THE TEXT. A public key and a signature travel as text: each 24-bit limb is four characters of A-Z a-z 0-9 + /,
-- most significant limb first, 43 limbs, so always 172 characters. No "|" (the game's escape character) and no
-- newline, so they pass through chat-addon messages and SavedVariables untouched.
--
-- THE PADDING. The number signed is 00 01 FF .. FF 00 followed by the 32 bytes of SHA-256(message), 128 bytes in
-- all, read as one big-endian number (PKCS #1 v1.5 style, without the DigestInfo prefix). No randomness: the same
-- key and message always give the same signature.

local _, GK = ...

local Seal = {}
GK.Seal = Seal

local floor = math.floor
local byte, char, format = string.byte, string.char, string.format
local concat = table.concat

local W = 16777216          -- 2^24, one limb
local M32 = 4294967296      -- 2^32, one SHA-256 word
local LIMBS = 43            -- 43 * 24 = 1032 bits, room for a 1024-bit modulus
local HALF = 22             -- 22 * 24 = 528 bits, room for a 512-bit prime
local TEXT_LENGTH = LIMBS * 4
local E = 65537

Seal.E = E
Seal.BITS = 1024
Seal.TEXT_LENGTH = TEXT_LENGTH
Seal.ROUNDS = 8             -- Miller-Rabin rounds per prime (base 2, then seven random bases)
Seal.BREATHE_EVERY = 32     -- Montgomery multiplications between two calls of breathe

-- ---------------------------------------------------------------------------
-- 32-bit words, for SHA-256
-- ---------------------------------------------------------------------------
-- The bit library when the game or LuaJIT has it (its answers are signed, so each is brought back to 0 .. 2^32-1);
-- otherwise the same operations by arithmetic, four bits at a time. Seal.HAS_BIT says which one is in use.

local bitlib = rawget(_G, "bit")
local band, bxor, rshift, lshift
if bitlib and bitlib.band and bitlib.bxor and bitlib.rshift and bitlib.lshift then
	local b_and, b_xor, b_rshift, b_lshift = bitlib.band, bitlib.bxor, bitlib.rshift, bitlib.lshift
	band = function(a, c) return b_and(a, c) % M32 end
	bxor = function(a, c) return b_xor(a, c) % M32 end
	rshift = function(a, n) return b_rshift(a, n) % M32 end
	lshift = function(a, n) return b_lshift(a, n) % M32 end
	Seal.HAS_BIT = true
else
	local AND, XOR = {}, {}
	for x = 0, 15 do
		for y = 0, 15 do
			local a, o, p, xx, yy = 0, 0, 1, x, y
			for _ = 1, 4 do
				local bx, by = xx % 2, yy % 2
				if bx == 1 and by == 1 then a = a + p end
				if bx ~= by then o = o + p end
				xx, yy, p = (xx - bx) / 2, (yy - by) / 2, p * 2
			end
			AND[x * 16 + y], XOR[x * 16 + y] = a, o
		end
	end
	local function Nibbles(t, a, c)
		local r, p = 0, 1
		for _ = 1, 8 do
			local na, nc = a % 16, c % 16
			r = r + t[na * 16 + nc] * p
			a, c, p = (a - na) / 16, (c - nc) / 16, p * 16
		end
		return r
	end
	band = function(a, c) return Nibbles(AND, a % M32, c % M32) end
	bxor = function(a, c) return Nibbles(XOR, a % M32, c % M32) end
	rshift = function(a, n) return floor((a % M32) / 2 ^ n) end
	lshift = function(a, n) return ((a % M32) % 2 ^ (32 - n)) * 2 ^ n end
	Seal.HAS_BIT = false
end

local function ror(x, n)
	return (rshift(x, n) + lshift(x, 32 - n)) % M32
end

local K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

--- SHA-256 of a string of bytes, as 32 raw bytes.
local function Sha256Raw(msg)
	local len = #msg
	local bits = len * 8
	local hiLen, loLen = floor(bits / M32), bits % M32
	local tail = { msg, "\128", string.rep("\0", (55 - len) % 64) }
	for i = 3, 0, -1 do tail[#tail + 1] = char(floor(hiLen / 256 ^ i) % 256) end
	for i = 3, 0, -1 do tail[#tail + 1] = char(floor(loLen / 256 ^ i) % 256) end
	local data = concat(tail)

	local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
	local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
	local w = {}
	for chunk = 1, #data, 64 do
		for i = 0, 15 do
			local a, b, c, d = byte(data, chunk + i * 4, chunk + i * 4 + 3)
			w[i] = ((a * 256 + b) * 256 + c) * 256 + d
		end
		for i = 16, 63 do
			local x, y = w[i - 15], w[i - 2]
			local s0 = bxor(bxor(ror(x, 7), ror(x, 18)), rshift(x, 3))
			local s1 = bxor(bxor(ror(y, 17), ror(y, 19)), rshift(y, 10))
			w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % M32
		end
		local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
		for i = 0, 63 do
			local S1 = bxor(bxor(ror(e, 6), ror(e, 11)), ror(e, 25))
			local ch = bxor(band(e, f), band(M32 - 1 - e, g))
			local t1 = (h + S1 + ch + K[i + 1] + w[i]) % M32
			local S0 = bxor(bxor(ror(a, 2), ror(a, 13)), ror(a, 22))
			local maj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
			local t2 = (S0 + maj) % M32
			h, g, f, e, d, c, b, a = g, f, e, (d + t1) % M32, c, b, a, (t1 + t2) % M32
		end
		h0, h1, h2, h3 = (h0 + a) % M32, (h1 + b) % M32, (h2 + c) % M32, (h3 + d) % M32
		h4, h5, h6, h7 = (h4 + e) % M32, (h5 + f) % M32, (h6 + g) % M32, (h7 + h) % M32
	end

	local out = {}
	for _, v in ipairs({ h0, h1, h2, h3, h4, h5, h6, h7 }) do
		out[#out + 1] = char(floor(v / 16777216) % 256, floor(v / 65536) % 256, floor(v / 256) % 256, v % 256)
	end
	return concat(out)
end

--- SHA-256 of a string of bytes, as 64 lowercase hex characters.
function Seal.Sha256(bytes)
	local raw = Sha256Raw(tostring(bytes))
	return (raw:gsub(".", function(c) return format("%02x", byte(c)) end))
end

-- ---------------------------------------------------------------------------
-- Big numbers: arrays of 24-bit limbs, least significant first (index 1)
-- ---------------------------------------------------------------------------

local function Zero(s)
	local r = {}
	for i = 1, s do r[i] = 0 end
	return r
end

local function Small(v, s)
	local r = Zero(s)
	r[1] = v
	return r
end

local function Copy(a, s)
	local r = {}
	for i = 1, s do r[i] = a[i] or 0 end
	return r
end

--- -1, 0 or 1 as a is less than, equal to or more than b (both s limbs).
local function Cmp(a, b, s)
	for i = s, 1, -1 do
		local x, y = a[i], b[i]
		if x ~= y then return x < y and -1 or 1 end
	end
	return 0
end

--- a - b into a, in place (a >= b, or the borrow out of the top is dropped, as the callers intend).
local function SubInPlace(a, b, s)
	local borrow = 0
	for i = 1, s do
		local x = a[i] - b[i] - borrow
		if x < 0 then a[i], borrow = x + W, 1 else a[i], borrow = x, 0 end
	end
	return a
end

--- a * b, a of sa limbs and b of sb limbs, into sa + sb limbs (schoolbook, carrying every step).
local function Mul(a, sa, b, sb)
	local r = Zero(sa + sb)
	for i = 1, sa do
		local ai, carry = a[i], 0
		if ai ~= 0 then
			for j = 1, sb do
				local x = r[i + j - 1] + ai * b[j] + carry
				carry = floor(x / W)
				r[i + j - 1] = x - carry * W
			end
			local k = i + sb
			while carry > 0 do
				local x = r[k] + carry
				carry = floor(x / W)
				r[k] = x - carry * W
				k = k + 1
			end
		end
	end
	return r
end

--- a * k + add, k and add small (under 2^28), into s limbs; the carry out of the top is returned, not kept.
local function MulSmallAdd(a, s, k, add)
	local r, carry = {}, add
	for i = 1, s do
		local x = a[i] * k + carry
		carry = floor(x / W)
		r[i] = x - carry * W
	end
	return r, carry
end

--- a / k for small k (under 2^28): the quotient and the remainder.
local function DivSmall(a, s, k)
	local r, rem = {}, 0
	for i = s, 1, -1 do
		local x = rem * W + a[i]
		local q = floor(x / k)
		r[i], rem = q, x - q * k
	end
	return r, rem
end

local function ModSmall(a, s, k)
	local rem = 0
	for i = s, 1, -1 do rem = (rem * W + a[i]) % k end
	return rem
end

--- a + v for a small v, in place (no carry out of the top expected).
local function AddSmallInPlace(a, s, v)
	local i = 1
	while v > 0 and i <= s do
		local x = a[i] + v
		v = floor(x / W)
		a[i] = x - v * W
		i = i + 1
	end
	return a
end

-- ---------------------------------------------------------------------------
-- Montgomery arithmetic modulo an odd n
-- ---------------------------------------------------------------------------
-- A modulus's context holds n, its size s, n' = -n^-1 mod 2^24, R^2 mod n (R = 2^(24 s)) and 1 in Montgomery form.
-- A number x is carried as x R mod n; MontMul(aR, bR) = abR mod n.

--- n' for the low limb n0 (odd): -n0^-1 modulo 2^24, by Newton's iteration (each step doubles the bits right).
local function NegInverse(n0)
	local inv = n0                      -- right in the low 3 bits for any odd n0
	for _ = 1, 5 do
		local t = (n0 * inv) % W
		inv = (inv * ((2 - t) % W)) % W
	end
	return (W - inv) % W
end

--- a * b * R^-1 mod n, a and b already below n (CIOS, every intermediate below 2^50).
local function MontMul(ctx, a, b)
	local n, s, ninv, t = ctx.n, ctx.s, ctx.ninv, ctx.t
	for i = 1, s + 2 do t[i] = 0 end
	for i = 1, s do
		local bi, C = b[i], 0
		for j = 1, s do
			local x = t[j] + a[j] * bi + C
			C = floor(x / W)
			t[j] = x - C * W
		end
		local x = t[s + 1] + C
		C = floor(x / W)
		t[s + 1], t[s + 2] = x - C * W, C

		local m = (t[1] * ninv) % W
		x = t[1] + m * n[1]
		C = floor(x / W)
		for j = 2, s do
			x = t[j] + m * n[j] + C
			C = floor(x / W)
			t[j - 1] = x - C * W
		end
		x = t[s + 1] + C
		C = floor(x / W)
		t[s] = x - C * W
		t[s + 1] = t[s + 2] + C
	end
	local r = {}
	for i = 1, s do r[i] = t[i] end
	if t[s + 1] ~= 0 or Cmp(r, n, s) >= 0 then SubInPlace(r, n, s) end
	if ctx.tick then ctx.tick() end
	return r
end

--- The context for an odd modulus n of s limbs (n's top limb nonzero).
local function Context(n, s)
	local ctx = { n = n, s = s, ninv = NegInverse(n[1]), t = {} }
	-- R^2 mod n: 1 doubled 2 * 24 * s times, each time taking n off when it reaches n.
	local x = Small(1, s)
	for _ = 1, 48 * s do
		local carry = 0
		for i = 1, s do
			local v = x[i] * 2 + carry
			if v >= W then x[i], carry = v - W, 1 else x[i], carry = v, 0 end
		end
		if carry == 1 or Cmp(x, n, s) >= 0 then SubInPlace(x, n, s) end
	end
	ctx.r2 = x
	ctx.one = MontMul(ctx, Small(1, s), x)   -- R mod n
	return ctx
end

local function ToMont(ctx, a) return MontMul(ctx, a, ctx.r2) end
local function FromMont(ctx, a) return MontMul(ctx, a, Small(1, ctx.s)) end

--- base^exp mod n, base below n (plain form in and out), exp any array of limbs; four bits at a time.
local function PowMod(ctx, base, exp, es)
	local s = ctx.s
	local pre = { [0] = ctx.one }
	pre[1] = ToMont(ctx, base)
	for k = 2, 15 do pre[k] = MontMul(ctx, pre[k - 1], pre[1]) end
	local x, started = ctx.one, false
	for i = es, 1, -1 do
		local limb = exp[i]
		for shift = 5, 0, -1 do
			local nib = floor(limb / 16 ^ shift) % 16
			if started then
				for _ = 1, 4 do x = MontMul(ctx, x, x) end
			end
			if nib ~= 0 then
				x = started and MontMul(ctx, x, pre[nib]) or pre[nib]
				started = true
			end
		end
	end
	if not started then return Small(1, s) end
	return FromMont(ctx, x)
end

--- A tick that calls breathe(1) every Seal.BREATHE_EVERY multiplications, or nil when there is no breathe.
local function Ticker(breathe)
	if type(breathe) ~= "function" then return nil end
	local count = 0
	return function()
		count = count + 1
		if count >= Seal.BREATHE_EVERY then
			count = 0
			breathe(1)
		end
	end
end

-- ---------------------------------------------------------------------------
-- Text: four characters per limb, most significant limb first
-- ---------------------------------------------------------------------------

local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local DIGIT, VALUE = {}, {}
for i = 1, 64 do
	local c = ALPHABET:sub(i, i)
	DIGIT[i - 1], VALUE[byte(c)] = c, i - 1
end

local function Encode(a)
	local out = {}
	for i = LIMBS, 1, -1 do
		local v = a[i]
		out[#out + 1] = DIGIT[floor(v / 262144)] .. DIGIT[floor(v / 4096) % 64] .. DIGIT[floor(v / 64) % 64] .. DIGIT[v % 64]
	end
	return concat(out)
end

--- The limbs a text stands for, or nil when it is not exactly 172 characters of the alphabet.
local function Decode(text)
	if type(text) ~= "string" or #text ~= TEXT_LENGTH then return nil end
	local a = {}
	for i = 1, LIMBS do
		local at = TEXT_LENGTH - i * 4
		local c1, c2, c3, c4 = byte(text, at + 1, at + 4)
		local v1, v2, v3, v4 = VALUE[c1], VALUE[c2], VALUE[c3], VALUE[c4]
		if not (v1 and v2 and v3 and v4) then return nil end
		a[i] = ((v1 * 64 + v2) * 64 + v3) * 64 + v4
	end
	return a
end

--- The limbs of a modulus text, or nil when it is not a 1024-bit odd number.
local function DecodeModulus(text)
	local n = Decode(text)
	if not n then return nil end
	local top = n[LIMBS]
	if top < 32768 or top >= 65536 or n[1] % 2 == 0 then return nil end
	return n
end

-- One context per modulus text, so checking many pushes from one guild master works out R^2 once.
local contexts, contextCount = {}, 0
local function ContextFor(text, n)
	local ctx = contexts[text]
	if ctx then return ctx end
	if contextCount >= 8 then contexts, contextCount = {}, 0 end
	ctx = Context(n, LIMBS)
	contexts[text], contextCount = ctx, contextCount + 1
	return ctx
end

-- ---------------------------------------------------------------------------
-- The padded digest: 00 01 FF..FF 00 || SHA-256(message), 128 bytes, as one number
-- ---------------------------------------------------------------------------

local function Padded(message)
	local digest = Sha256Raw(message)
	local block = "\0\1" .. string.rep("\255", 128 - 3 - #digest) .. "\0" .. digest
	local a = {}
	for i = 1, LIMBS do
		local last = 128 - (i - 1) * 3     -- the byte position of this limb's lowest byte
		local v, p = 0, 1
		for k = 0, 2 do
			local at = last - k
			if at >= 1 then v = v + byte(block, at) * p end
			p = p * 256
		end
		a[i] = v
	end
	return a
end

-- ---------------------------------------------------------------------------
-- Making a key
-- ---------------------------------------------------------------------------

local SMALL_PRIMES = {}
do
	local LIMIT = 4096
	local composite = {}
	for i = 3, LIMIT, 2 do
		if not composite[i] then
			SMALL_PRIMES[#SMALL_PRIMES + 1] = i
			for j = i * i, LIMIT, 2 * i do composite[j] = true end
		end
	end
end

local function RandomBelow(random, n)
	local v = tonumber(random(n)) or 0
	v = floor(v)
	if v < 0 or v >= n then v = v % n end
	return v
end

--- Is the odd number p (s limbs) probably prime? Miller-Rabin, base 2 then random bases below p.
local function ProbablyPrime(p, s, random, tick)
	local ctx = Context(p, s)
	ctx.tick = tick
	local pm1 = Copy(p, s)
	pm1[1] = pm1[1] - 1                     -- p is odd, so no borrow
	-- p - 1 = d * 2^r
	local d, r = Copy(pm1, s), 0
	while d[1] % 2 == 0 do
		d = DivSmall(d, s, 2)
		r = r + 1
	end
	local oneM = ctx.one
	local minusOneM = SubInPlace(Copy(p, s), oneM, s)
	for round = 1, Seal.ROUNDS do
		local a
		if round == 1 then
			a = Small(2, s)
		else
			a = {}
			for i = 1, s - 1 do a[i] = RandomBelow(random, W) end
			a[s] = RandomBelow(random, p[s])     -- the top limb below p's, so a < p
			local tiny = a[1] < 2
			for i = 2, s do if a[i] ~= 0 then tiny = false end end
			if tiny then a[1] = 2 end
		end
		local x = ToMont(ctx, PowMod(ctx, a, d, s))
		if Cmp(x, oneM, s) ~= 0 and Cmp(x, minusOneM, s) ~= 0 then
			local witness = true
			for _ = 1, r - 1 do
				x = MontMul(ctx, x, x)
				if Cmp(x, minusOneM, s) == 0 then witness = false; break end
				if Cmp(x, oneM, s) == 0 then break end
			end
			if witness then return false end
		end
	end
	return true
end

--- A random 512-bit prime p (top two bits set, so two of them make a 1024-bit n) with p - 1 not a multiple of e.
local function RandomPrime(random, tick, breathe)
	while true do
		local base = {}
		for i = 1, HALF - 1 do base[i] = RandomBelow(random, W) end
		base[HALF] = 192 + RandomBelow(random, 64)  -- 512 = 21 * 24 + 8: the top limb holds 8 bits, the top two set
		if base[1] % 2 == 0 then base[1] = base[1] + 1 end
		local residues = {}
		for i, q in ipairs(SMALL_PRIMES) do residues[i] = ModSmall(base, HALF, q) end
		local eResidue = ModSmall(base, HALF, E)
		for offset = 0, 65536, 2 do
			if breathe and offset % 512 == 0 then breathe(1) end
			local ok = (eResidue + offset) % E ~= 1
			if ok then
				for i, q in ipairs(SMALL_PRIMES) do
					if (residues[i] + offset) % q == 0 then ok = false; break end
				end
			end
			if ok then
				local p = AddSmallInPlace(Copy(base, HALF), HALF, offset)
				if p[HALF] < 256 and ProbablyPrime(p, HALF, random, tick) then return p end
			end
		end
	end
end

--- x^-1 mod m for small coprime x and m (extended Euclid on ordinary numbers).
local function SmallInverse(x, m)
	local r0, r1, t0, t1 = m, x % m, 0, 1
	while r1 ~= 0 do
		local q = floor(r0 / r1)
		r0, r1 = r1, r0 - q * r1
		t0, t1 = t1, t0 - q * t1
	end
	if r0 ~= 1 then return nil end
	return t0 % m
end

--- A new seal key. `random` is an optional fn(n) giving an integer in 0 .. n-1 (math.random by default); `breathe`
--- an optional fn(units) called now and then so a coroutine runner can yield. Returns plain data, safe to save:
--- { n = public text, d = private text, e = 65537, bits = 1024 }. Keep d on the guild master's computer only.
function Seal.NewKey(random, breathe)
	if type(random) ~= "function" then random = function(n) return math.random(n) - 1 end end
	if type(breathe) ~= "function" then breathe = nil end
	local tick = Ticker(breathe)
	while true do
		local p = RandomPrime(random, tick, breathe)
		local q = RandomPrime(random, tick, breathe)
		if Cmp(p, q, HALF) ~= 0 then
			local n = Copy(Mul(p, HALF, q, HALF), LIMBS)
			local pm1, qm1 = Copy(p, HALF), Copy(q, HALF)
			pm1[1], qm1[1] = pm1[1] - 1, qm1[1] - 1
			local phi = Copy(Mul(pm1, HALF, qm1, HALF), LIMBS + 1)
			-- d = (1 + k phi) / e with k = -phi^-1 mod e, so d e = 1 + k phi, which is 1 modulo phi.
			local inv = SmallInverse(ModSmall(phi, LIMBS + 1, E), E)
			if inv and n[LIMBS] >= 32768 and n[LIMBS] < 65536 then
				local k = (E - inv) % E
				local kphi = MulSmallAdd(phi, LIMBS + 1, k, 1)
				local d, rem = DivSmall(kphi, LIMBS + 1, E)
				if rem == 0 and d[LIMBS + 1] == 0 then
					local key = { n = Encode(n), d = Encode(Copy(d, LIMBS)), e = E, bits = 1024 }
					-- a key that cannot seal and check its own words is never handed out
					local probe = "GuildKeeper seal self-check"
					if Seal.Verify(key.n, probe, Seal.Sign(key, probe, breathe)) then return key end
				end
			end
		end
	end
end

--- The public half of a key, as text (172 characters), or nil when `key` is not a key.
function Seal.Public(key)
	if type(key) ~= "table" or not DecodeModulus(key.n) then return nil end
	return key.n
end

--- The seal on `message` made with `key` (from Seal.NewKey, or a saved copy of one), as text (172 characters).
--- The same key and message always give the same text. Nil when the key or the message is not usable.
function Seal.Sign(key, message, breathe)
	if type(key) ~= "table" or type(message) ~= "string" then return nil end
	local n, d = DecodeModulus(key.n), Decode(key.d)
	if not n or not d or Cmp(d, n, LIMBS) >= 0 then return nil end
	local ctx = Context(n, LIMBS)
	ctx.tick = Ticker(breathe)
	return Encode(PowMod(ctx, Padded(message), d, LIMBS))
end

local EXPONENT = Small(E, 1)

local function VerifyInner(publicText, message, signatureText)
	if type(message) ~= "string" then return false end
	local n = DecodeModulus(publicText)
	local s = Decode(signatureText)
	if not n or not s or Cmp(s, n, LIMBS) >= 0 then return false end
	local ctx = ContextFor(publicText, n)
	local saved = ctx.tick
	ctx.tick = nil
	local m = PowMod(ctx, s, EXPONENT, 1)
	ctx.tick = saved
	return Cmp(m, Padded(message), LIMBS) == 0
end

--- True when `signatureText` is the seal of the key whose public text is `publicText` on exactly `message`; false
--- otherwise, and false (never an error) for anything malformed.
function Seal.Verify(publicText, message, signatureText)
	local ok, result = pcall(VerifyInner, publicText, message, signatureText)
	return ok and result == true
end

--- A short name for a public key, for display and logs: the first 16 hex characters of its SHA-256.
function Seal.Fingerprint(publicText)
	if type(publicText) ~= "string" then return nil end
	return Seal.Sha256(publicText):sub(1, 16)
end
