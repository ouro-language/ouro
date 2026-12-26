# std/set.ouro

[Module index](README.md) · 25 declarations

## def Set

```ouro
def Set (A : Type) : Type
```

Use the same total order for every operation on a set. EQ identifies equivalent keys.

## def ordered_set_empty

```ouro
def ordered_set_empty (A : Type) : Set A
```

## def ordered_set_null

```ouro
def ordered_set_null (A : Type) (items : Set A) : Bool
```

## def ordered_set_size

```ouro
def ordered_set_size (A : Type) (items : Set A) : Nat
```

## def ordered_set_height

```ouro
def ordered_set_height (A : Type) (items : Set A) : Nat
```

## def ordered_set_singleton

```ouro
def ordered_set_singleton (A : Type) (key : A) : Set A
```

## def ordered_set_get

```ouro
def ordered_set_get (A : Type) (compare : A -> A -> Ordering) (key : A) : Set A -> Maybe A
```

## def ordered_set_mem

```ouro
def ordered_set_mem (A : Type) (compare : A -> A -> Ordering) (key : A) (items : Set A) : Bool
```

## def ordered_set_nth

```ouro
def ordered_set_nth (A : Type) (index : Nat) (items : Set A) : Maybe A
```

Indices start at zero in ascending key order.

## def ordered_set_min

```ouro
def ordered_set_min (A : Type) (items : Set A) : Maybe A
```

## def ordered_set_max

```ouro
def ordered_set_max (A : Type) (items : Set A) : Maybe A
```

## def ordered_set_insert

```ouro
def ordered_set_insert (A : Type) (compare : A -> A -> Ordering) (key : A) : Set A -> Set A
```

An equivalent key keeps its stored representative.

## def ordered_set_delete

```ouro
def ordered_set_delete (A : Type) (compare : A -> A -> Ordering) (key : A) : Set A -> Set A
```

## def ordered_set_fold

```ouro
def ordered_set_fold (A : Type) (B : Type) (step : A -> B -> B) (initial : B)
    (items : Set A) : B
```

Right fold over the keys in ascending order.

## def ordered_set_to_list

```ouro
def ordered_set_to_list (A : Type) (items : Set A) : List A
```

## def ordered_set_from_list

```ouro
def ordered_set_from_list (A : Type) (compare : A -> A -> Ordering) (values : List A) : Set A
```

Stable sorting keeps the first input value for each key.

## def ordered_set_filter

```ouro
def ordered_set_filter (A : Type) (keep : A -> Bool) (items : Set A) : Set A
```

## def ordered_set_map

```ouro
def ordered_set_map (A : Type) (B : Type) (compare : B -> B -> Ordering) (f : A -> B)
    (items : Set A) : Set B
```

## def ordered_set_union

```ouro
def ordered_set_union (A : Type) (compare : A -> A -> Ordering) : Set A -> Set A -> Set A
```

## def ordered_set_intersect

```ouro
def ordered_set_intersect (A : Type) (compare : A -> A -> Ordering) : Set A -> Set A -> Set A
```

## def ordered_set_diff

```ouro
def ordered_set_diff (A : Type) (compare : A -> A -> Ordering) : Set A -> Set A -> Set A
```

## def ordered_set_symmetric_diff

```ouro
def ordered_set_symmetric_diff (A : Type) (compare : A -> A -> Ordering) : Set A -> Set A -> Set A
```

## def ordered_set_equal

```ouro
def ordered_set_equal (A : Type) (compare : A -> A -> Ordering) (left : Set A) (right : Set A) : Bool
```

## def ordered_set_subset

```ouro
def ordered_set_subset (A : Type) (compare : A -> A -> Ordering) (left : Set A) (right : Set A) : Bool
```

## def ordered_set_disjoint

```ouro
def ordered_set_disjoint (A : Type) (compare : A -> A -> Ordering) (left : Set A) (right : Set A) : Bool
```
