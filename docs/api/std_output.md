# std/output.ouro

Standard output, standard error and exit for small programs and tests. Import `std/io.ouro` for input, process and environment helpers.

[Module index](README.md) · 7 declarations

## def io_unit

```ouro
def io_unit : IO Unit
```

## def print

```ouro
def print (s : String) : IO Unit
```

## def eprint

```ouro
def eprint (s : String) : IO Unit
```

## def println

```ouro
def println (s : String) : IO Unit
```

## def eprintln

```ouro
def eprintln (s : String) : IO Unit
```

## def exit

```ouro
def exit (n : Nat) : IO Unit
```

## def io_foreach

```ouro
def io_foreach (A : Type) (f : A -> IO Unit) : List A -> IO Unit
```

Structural walk over the list, so no fuel argument is needed.
