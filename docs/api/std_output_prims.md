# std/output_prims.ouro

Checked IO effects, standard stream writes and process exit. The output path needs the stream adapter and the managed runtime.

[Module index](README.md) · 6 declarations

## def IO

```ouro
def IO (A : Type) : Type
```

IO and raw system actions share one checked effect constructor.

## def io_pure

```ouro
def io_pure (A : Type) (value : A) : IO A
```

## def io_bind

```ouro
def io_bind (A : Type) (B : Type) (action : IO A) (next : A -> IO B) : IO B
```

## intrinsic prim_stdout_write

```ouro
intrinsic prim_stdout_write : String -> IO Unit
```

## intrinsic prim_stderr_write

```ouro
intrinsic prim_stderr_write : String -> IO Unit
```

## intrinsic prim_exit

```ouro
intrinsic prim_exit : Nat -> IO Unit
```
