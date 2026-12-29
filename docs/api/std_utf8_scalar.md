# std/utf8_scalar.ouro

Checked UTF-8 encoding, decoding and scalar indexing on byte lists.

[Module index](README.md) · 9 declarations

## def utf8_scalar_valid

```ouro
def utf8_scalar_valid (value : Nat) : Bool
```

Unicode scalars exclude surrogate code points and values above U+10FFFF.

## def utf8_scalar_bytes

```ouro
def utf8_scalar_bytes (value : Nat) : List Nat
```

The caller must first establish utf8_scalar_valid value.

## def utf8_scalar_checked

```ouro
def utf8_scalar_checked (value : Nat) : Maybe (List Nat)
```

Reject invalid scalars instead of encoding an out-of-range byte sequence.

## def utf8_prefix_width

```ouro
def utf8_prefix_width (first second : Nat) : Nat
```

Return 1 for ASCII, or 0 for an invalid prefix. For a multibyte prefix, return its width after checking the second byte. Each remaining byte must be in 128..191.

## def utf8_decode

```ouro
def utf8_decode (bytes : List Nat) : Maybe (List Nat)
```

Return Unicode scalars. Reject invalid, overlong and truncated sequences.

## def utf8_encode

```ouro
def utf8_encode (scalars : List Nat) : Maybe (List Nat)
```

Return canonical UTF-8 bytes. Reject the entire input on any invalid scalar.

## def utf8_length

```ouro
def utf8_length (bytes : List Nat) : Maybe Nat
```

Count scalars, including combining marks. Return Nothing on malformed UTF-8.

## def utf8_at

```ouro
def utf8_at (bytes : List Nat) (index : Nat) : Maybe Nat
```

Use a zero-based scalar index. Reject malformed UTF-8 anywhere or an absent index.

## def utf8_slice

```ouro
def utf8_slice (bytes : List Nat) (start count : Nat) : Maybe (List Nat)
```

Return UTF-8 bytes for count scalars from zero-based start. Reject malformed input or a range past the end. An empty slice at the end is valid.
