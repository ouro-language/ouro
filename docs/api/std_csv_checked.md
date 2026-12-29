# std/csv_checked.ouro

[Module index](README.md) · 6 declarations

## inductive CsvError

```ouro
inductive CsvError : Type
```

Byte offsets start at 0. Physical lines and fields start at 1. An unclosed field points to the byte just past the input.

## def csv_error_message

```ouro
def csv_error_message (error : CsvError) : String
```

## def csv_fold_checked

```ouro
def csv_fold_checked (A : Type) (step : A -> List String -> A) (initial : A)
    (text : String) : Either CsvError A
```

Visit complete records in input order. A syntax error discards the accumulator.

## def csv_parse_checked

```ouro
def csv_parse_checked (text : String) : Either CsvError (List (List String))
```

Reject stray quotes, data after a closing quote and unterminated quoted fields.

## inductive CsvWriteError

```ouro
inductive CsvWriteError : Type
```

## def csv_print_checked

```ouro
def csv_print_checked (rows : List (List String)) : Either CsvWriteError String
```

A zero-field row would disappear as a blank line. Report its one-based index.
