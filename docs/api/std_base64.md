# std/base64.ouro

[Module index](README.md) · 9 declarations

## inductive Base64Error

```ouro
inductive Base64Error : Type
```

Input offsets count bytes from zero. A missing byte points to the end of input.

## def b64_decode_checked

```ouro
def b64_decode_checked (max_input_bytes : Nat) (input : String) : Either Base64Error CheckedBytes
```

Require the standard alphabet and padding on every incomplete group. Check the encoded byte limit before reading digits.

## def b64url_decode_checked

```ouro
def b64url_decode_checked (max_input_bytes : Nat) (input : String) : Either Base64Error CheckedBytes
```

Require the URL alphabet and reject padding. Unused bits must be zero.

## def b64_decode

```ouro
def b64_decode (codes : List Nat) : Maybe (List Nat)
```

Check the original character codes before any conversion to bytes.

## def b64_decode_str

```ouro
def b64_decode_str (input : String) : Maybe String
```

## def b64url_decode_str

```ouro
def b64url_decode_str (input : String) : Maybe String
```

## def b64url_encode_str

```ouro
def b64url_encode_str (input : String) : String
```

## def b64_encode_checked

```ouro
def b64_encode_checked (input : CheckedBytes) : String
```

## def b64url_encode_checked

```ouro
def b64url_encode_checked (input : CheckedBytes) : String
```
