# std/property.ouro

[Module index](README.md) · 5 declarations

## inductive PropertyResult

```ouro
inductive PropertyResult (A : Type) : Type
```

Counts include the failing case. The first case has number 1.

## def property_cases

```ouro
def property_cases (A : Type) (limit : Nat) (values : List A) (holds : A -> Bool) : PropertyResult A
```

Check values in input order. Repeated values count as separate cases.

## def property_pairs

```ouro
def property_pairs (A B : Type) (limit : Nat) (xs : List A) (ys : List B)
    (holds : A -> B -> Bool) : PropertyResult (Pair A B)
```

For each x, check every y before moving to the next x.

## def property_lists

```ouro
def property_lists (A : Type) (limit max_length : Nat) (alphabet : List A)
    (holds : List A -> Bool) : PropertyResult (List A)
```

Check lists from length zero through max_length, in alphabet order at each length.

## def property_test

```ouro
def property_test (A : Type) (name : String) (show : A -> String) (result : PropertyResult A) : Test
```

Only a complete, nonempty check passes. Render the first failing input on one line.
