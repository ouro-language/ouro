# std/table_checked.ouro

[Module index](README.md) · 4 declarations

## inductive TableError

```ouro
inductive TableError : Type
```

Rows and columns start at 1. The header is row 1. TableRowWidth stores the row number, expected width and actual width.

## def table_validate

```ouro
def table_validate (rows : List (List String)) : Either TableError Unit
```

Check nonempty, distinct column names before checking row widths.

## def table_from_csv_checked

```ouro
def table_from_csv_checked (text : String) : Either TableError (List (List String))
```

CSV syntax errors take precedence over header and row errors.

## def table_error_message

```ouro
def table_error_message (error : TableError) : String
```
