//// Decoders that turn a result row into a typed value.
////
//// If you also use `gleam/dynamic/decode`, import this module under another
//// name, such as `import glite/decode as row`.
////
//// ```gleam
//// import glite/decode
////
//// let user = {
////   use id <- decode.element(0, decode.int)
////   use name <- decode.element(1, decode.text)
////   use email <- decode.element(2, decode.optional(decode.text))
////   decode.success(User(id:, name:, email:))
//// }
//// ```

import gleam/bit_array
import gleam/int
import gleam/option.{type Option, None, Some}
import glite/error.{type Error}
import glite/value.{type Value}

/// Decodes one row, a list of column values.
pub opaque type RowDecoder(a) {
  RowDecoder(run: fn(List(Value)) -> Result(a, Failure))
}

/// Decodes one column value. The error is a short description.
pub type ValueDecoder(a) =
  fn(Value) -> Result(a, String)

type Failure {
  Failure(message: String, column: Int)
}

/// Run a decoder on one row. `row` is the row's position in its result, used
/// in the error.
pub fn run(
  decoder: RowDecoder(a),
  row: List(Value),
  at row_index: Int,
) -> Result(a, Error) {
  case decoder.run(row) {
    Ok(value) -> Ok(value)
    Error(Failure(message:, column:)) ->
      Error(error.Decode(message:, row: row_index, column:))
  }
}

/// Decode the column at `index`, counting from 0, then carry on with `next`.
/// Made for `use`.
pub fn element(
  index: Int,
  decoder: ValueDecoder(a),
  next: fn(a) -> RowDecoder(b),
) -> RowDecoder(b) {
  RowDecoder(fn(row) {
    case list_at(row, index) {
      Error(Nil) ->
        Error(Failure("there is no column " <> int.to_string(index), index))
      Ok(cell) ->
        case decoder(cell) {
          Ok(value) -> next(value).run(row)
          Error(message) -> Error(Failure(message, index))
        }
    }
  })
}

/// Finish a decoder with a value.
pub fn success(value: a) -> RowDecoder(a) {
  RowDecoder(fn(_row) { Ok(value) })
}

/// Change a decoded value with `f`.
///
/// ```gleam
/// let name_length = decode.map(name_decoder, string.length)
/// ```
pub fn map(decoder: RowDecoder(a), with f: fn(a) -> b) -> RowDecoder(b) {
  RowDecoder(fn(row) {
    case decoder.run(row) {
      Ok(value) -> Ok(f(value))
      Error(failure) -> Error(failure)
    }
  })
}

/// Decode the row with `decoder`, then decode the same row again with the
/// decoder `next` picks from the result. For rows whose shape depends on a
/// column, such as a `kind` column that says which other columns are set.
///
/// ```gleam
/// use kind <- decode.then(kind_decoder)
/// case kind {
///   "circle" -> circle_decoder
///   _ -> square_decoder
/// }
/// ```
pub fn then(
  decoder: RowDecoder(a),
  next: fn(a) -> RowDecoder(b),
) -> RowDecoder(b) {
  RowDecoder(fn(row) {
    case decoder.run(row) {
      Ok(value) -> next(value).run(row)
      Error(failure) -> Error(failure)
    }
  })
}

/// A decoder that always fails with `message`, reported at `column`. Use it
/// in `then` for a value no decoder should accept.
pub fn fail(message: String, at column: Int) -> RowDecoder(a) {
  RowDecoder(fn(_row) { Error(Failure(message, column)) })
}

/// Turn a `Result` into a `RowDecoder`, failing at `column` on `Error`.
/// Handy inside `then` when validating or parsing a decoded column into a
/// domain type.
pub fn from_result(result: Result(a, String), at column: Int) -> RowDecoder(a) {
  case result {
    Ok(value) -> success(value)
    Error(message) -> fail(message, at: column)
  }
}

/// Decode a single-column row (column 0) with `decoder`.
///
/// ```gleam
/// glite.query_one(conn, "SELECT COUNT(*) FROM users", [], decode.single(decode.int))
/// ```
pub fn single(decoder: ValueDecoder(a)) -> RowDecoder(a) {
  use value <- element(0, decoder)
  success(value)
}

/// An integer.
pub fn int(value: Value) -> Result(Int, String) {
  case value {
    value.Integer(n) -> Ok(n)
    other -> Error(expected("Integer", other))
  }
}

/// A float.
pub fn float(value: Value) -> Result(Float, String) {
  case value {
    value.Real(f) -> Ok(f)
    other -> Error(expected("Real", other))
  }
}

/// Text. Binary data that is valid UTF-8 is accepted too, because SQLite
/// doesn't always say which of the two a value is: text read from a column
/// declared as `BLOB` arrives as a `Blob`.
pub fn text(value: Value) -> Result(String, String) {
  case value {
    value.Text(s) -> Ok(s)
    value.Blob(bytes) ->
      case bit_array.to_string(bytes) {
        Ok(s) -> Ok(s)
        Error(Nil) -> Error("expected Text, got a Blob that is not valid UTF-8")
      }
    other -> Error(expected("Text", other))
  }
}

/// Binary data. Text is accepted too, as its UTF-8 bytes, because SQLite
/// doesn't always say which of the two a value is.
pub fn blob(value: Value) -> Result(BitArray, String) {
  case value {
    value.Blob(b) -> Ok(b)
    value.Text(s) -> Ok(<<s:utf8>>)
    other -> Error(expected("Blob", other))
  }
}

/// A boolean stored as the integer 0 or 1.
pub fn bool(value: Value) -> Result(Bool, String) {
  case value {
    value.Integer(0) -> Ok(False)
    value.Integer(1) -> Ok(True)
    value.Integer(n) -> Error("expected 0 or 1, got " <> int.to_string(n))
    other -> Error(expected("Integer 0 or 1", other))
  }
}

/// NULL becomes `None`; anything else goes through `decoder`.
pub fn optional(decoder: ValueDecoder(a)) -> ValueDecoder(Option(a)) {
  fn(value) {
    case value {
      value.Null -> Ok(None)
      _ ->
        case decoder(value) {
          Ok(v) -> Ok(Some(v))
          Error(e) -> Error(e)
        }
    }
  }
}

/// The value as it is.
pub fn raw(value: Value) -> Result(Value, String) {
  Ok(value)
}

fn list_at(list: List(a), index: Int) -> Result(a, Nil) {
  case list, index {
    [x, ..], 0 -> Ok(x)
    [_, ..rest], n if n > 0 -> list_at(rest, n - 1)
    _, _ -> Error(Nil)
  }
}

fn expected(wanted: String, got: Value) -> String {
  "expected " <> wanted <> ", got " <> value.type_name(got)
}
