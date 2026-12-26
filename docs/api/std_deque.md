# std/deque.ouro

[Module index](README.md) · 17 declarations

## def Deque

```ouro
def Deque (A : Type) : Type
```

## def deque_empty

```ouro
def deque_empty (A : Type) : Deque A
```

## def deque_singleton

```ouro
def deque_singleton (A : Type) (value : A) : Deque A
```

## def deque_size

```ouro
def deque_size (A : Type) (items : Deque A) : Nat
```

## def deque_null

```ouro
def deque_null (A : Type) (items : Deque A) : Bool
```

## def deque_reverse

```ouro
def deque_reverse (A : Type) (items : Deque A) : Deque A
```

## def deque_from_list

```ouro
def deque_from_list (A : Type) (values : List A) : Deque A
```

## def deque_front

```ouro
def deque_front (A : Type) (items : Deque A) : Maybe A
```

## def deque_back

```ouro
def deque_back (A : Type) (items : Deque A) : Maybe A
```

## def deque_push_front

```ouro
def deque_push_front (A : Type) (value : A) (items : Deque A) : Deque A
```

## def deque_push_back

```ouro
def deque_push_back (A : Type) (value : A) (items : Deque A) : Deque A
```

## def deque_pop_front

```ouro
def deque_pop_front (A : Type) (items : Deque A) : Maybe (Pair A (Deque A))
```

Split the remaining elements in half when one side empties. Pops take amortized constant time along a single sequence of versions.

## def deque_pop_back

```ouro
def deque_pop_back (A : Type) (items : Deque A) : Maybe (Pair A (Deque A))
```

## def deque_map

```ouro
def deque_map (A : Type) (B : Type) (f : A -> B) (items : Deque A) : Deque B
```

## def deque_fold

```ouro
def deque_fold (A : Type) (B : Type) (step : A -> B -> B) (initial : B)
    (items : Deque A) : B
```

Right fold in front-to-back order.

## def deque_to_list

```ouro
def deque_to_list (A : Type) (items : Deque A) : List A
```

## def deque_append

```ouro
def deque_append (A : Type) (left : Deque A) (right : Deque A) : Deque A
```
