# std/jsonx.ouro

Practical JSON object/array getters and schema-lite decoders.

[Module index](README.md) · 34 declarations

## def jsonx_null

```ouro
def jsonx_null : Json
```

## def jsonx_bool

```ouro
def jsonx_bool (b : Bool) : Json
```

## def jsonx_num_string

```ouro
def jsonx_num_string (n : String) : Json
```

## def jsonx_num_nat

```ouro
def jsonx_num_nat (n : Nat) : Json
```

## def jsonx_string

```ouro
def jsonx_string (s : String) : Json
```

## def jsonx_array

```ouro
def jsonx_array (xs : List Json) : Json
```

## def jsonx_object

```ouro
def jsonx_object (xs : List (Pair String Json)) : Json
```

## def jsonx_as_string

```ouro
def jsonx_as_string (j : Json) : Maybe String
```

## def jsonx_as_nat

```ouro
def jsonx_as_nat (j : Json) : Maybe Nat
```

## def jsonx_as_bool

```ouro
def jsonx_as_bool (j : Json) : Maybe Bool
```

## def jsonx_as_array

```ouro
def jsonx_as_array (j : Json) : Maybe (List Json)
```

## def jsonx_as_object

```ouro
def jsonx_as_object (j : Json) : Maybe (List (Pair String Json))
```

## def jsonx_obj_get_pairs

```ouro
def jsonx_obj_get_pairs (key : String) : List (Pair String Json) -> Maybe Json
```

## def jsonx_get

```ouro
def jsonx_get (j : Json) (key : String) : Maybe Json
```

## def jsonx_get_string

```ouro
def jsonx_get_string (j : Json) (key : String) : Maybe String
```

## def jsonx_get_nat

```ouro
def jsonx_get_nat (j : Json) (key : String) : Maybe Nat
```

## def jsonx_get_bool

```ouro
def jsonx_get_bool (j : Json) (key : String) : Maybe Bool
```

## def jsonx_get_array

```ouro
def jsonx_get_array (j : Json) (key : String) : Maybe (List Json)
```

## def jsonx_get_object

```ouro
def jsonx_get_object (j : Json) (key : String) : Maybe (List (Pair String Json))
```

## def jsonx_array_at

```ouro
def jsonx_array_at (j : Json) (index : Nat) : Maybe Json
```

## def jsonx_path

```ouro
def jsonx_path (j : Json) (path : List String) : Maybe Json
```

Path segments are literal object keys or zero-based decimal array indices.

## def jsonx_pointer_encode

```ouro
def jsonx_pointer_encode (path : List String) : String
```

The empty path selects the root. Each key adds a slash, even an empty key.

## def jsonx_pointer_decode

```ouro
def jsonx_pointer_decode (pointer : String) : Maybe (List String)
```

Array index rules apply only during lookup. Any token can be an object key.

## def jsonx_pointer

```ouro
def jsonx_pointer (j : Json) (pointer : String) : Maybe Json
```

An empty JSON Pointer selects the root. Invalid syntax, missing values and ambiguous object keys return Nothing.

## def jsonx_path_string

```ouro
def jsonx_path_string (j : Json) (path : List String) : Maybe String
```

## def jsonx_path_bool

```ouro
def jsonx_path_bool (j : Json) (path : List String) : Maybe Bool
```

## def jsonx_path_nat

```ouro
def jsonx_path_nat (j : Json) (path : List String) : Maybe Nat
```

## def jsonx_path_array

```ouro
def jsonx_path_array (j : Json) (path : List String) : Maybe (List Json)
```

## def jsonx_path_object

```ouro
def jsonx_path_object (j : Json) (path : List String) : Maybe (List (Pair String Json))
```

## def jsonx_object_keys

```ouro
def jsonx_object_keys (j : Json) : List String
```

## def jsonx_string_pair

```ouro
def jsonx_string_pair (p : Pair String String) : Pair String Json
```

## def jsonx_object_from_strings

```ouro
def jsonx_object_from_strings (pairs : List (Pair String String)) : Json
```

## def jsonx_parse_or_null

```ouro
def jsonx_parse_or_null (text : String) : Json
```

## def jsonx_render

```ouro
def jsonx_render (j : Json) : String
```
