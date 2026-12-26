# std/queue.ouro

[Module index](README.md) · 14 declarations

## def Queue

```ouro
def Queue (A : Type) : Type
```

A persistent FIFO queue. Pushing adds to the back and popping removes from the front.

## def queue_empty

```ouro
def queue_empty (A : Type) : Queue A
```

## def queue_singleton

```ouro
def queue_singleton (A : Type) (value : A) : Queue A
```

## def queue_from_list

```ouro
def queue_from_list (A : Type) (values : List A) : Queue A
```

## def queue_to_list

```ouro
def queue_to_list (A : Type) (items : Queue A) : List A
```

## def queue_size

```ouro
def queue_size (A : Type) (items : Queue A) : Nat
```

## def queue_null

```ouro
def queue_null (A : Type) (items : Queue A) : Bool
```

## def queue_peek

```ouro
def queue_peek (A : Type) (items : Queue A) : Maybe A
```

## def queue_back

```ouro
def queue_back (A : Type) (items : Queue A) : Maybe A
```

## def queue_push

```ouro
def queue_push (A : Type) (value : A) (items : Queue A) : Queue A
```

## def queue_pop

```ouro
def queue_pop (A : Type) (items : Queue A) : Maybe (Pair A (Queue A))
```

## def queue_append

```ouro
def queue_append (A : Type) (left : Queue A) (right : Queue A) : Queue A
```

## def queue_map

```ouro
def queue_map (A : Type) (B : Type) (f : A -> B) (items : Queue A) : Queue B
```

## def queue_fold

```ouro
def queue_fold (A : Type) (B : Type) (step : A -> B -> B) (initial : B)
    (items : Queue A) : B
```

Right fold in FIFO order.
