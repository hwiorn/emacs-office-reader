//! JSON in/out for command parameters and results.
//!
//! Lisp passes command parameters as a JSON object string ("" and "null"
//! mean no parameters); modules return results as JSON strings that Lisp
//! reads with `json-parse-string`.

use serde::de::DeserializeOwned;
use serde::Serialize;
use serde_json::{Map, Value};

/// Parse a parameter string into a JSON object.
pub fn parse_params(input: &str) -> Result<Map<String, Value>, String> {
    let trimmed = input.trim();
    if trimmed.is_empty() || trimmed == "null" {
        return Ok(Map::new());
    }
    match serde_json::from_str::<Value>(trimmed) {
        Ok(Value::Object(map)) => Ok(map),
        Ok(other) => Err(format!("command parameters must be a JSON object, got {other}")),
        Err(err) => Err(format!("invalid JSON parameters: {err}")),
    }
}

/// Deserialize a typed value from a JSON string.
pub fn from_json<T: DeserializeOwned>(input: &str) -> Result<T, String> {
    serde_json::from_str(input).map_err(|err| format!("invalid JSON: {err}"))
}

/// Serialize a value to a JSON string.
pub fn to_json<T: Serialize + ?Sized>(value: &T) -> Result<String, String> {
    serde_json::to_string(value).map_err(|err| format!("cannot encode JSON: {err}"))
}

/// An integer parameter, `default` when absent; an error when not an integer.
pub fn param_u64(params: &Map<String, Value>, key: &str, default: u64) -> Result<u64, String> {
    match params.get(key) {
        None | Some(Value::Null) => Ok(default),
        Some(value) => value
            .as_u64()
            .ok_or_else(|| format!("parameter `{key}` must be a non-negative integer")),
    }
}

/// A required string parameter.
pub fn param_str<'a>(params: &'a Map<String, Value>, key: &str) -> Result<&'a str, String> {
    params
        .get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("parameter `{key}` (string) is required"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_and_null_mean_no_parameters() {
        assert!(parse_params("").unwrap().is_empty());
        assert!(parse_params("  null ").unwrap().is_empty());
    }

    #[test]
    fn object_parameters_are_parsed() {
        let p = parse_params(r#"{"rows": 3, "text": "한글"}"#).unwrap();
        assert_eq!(param_u64(&p, "rows", 2).unwrap(), 3);
        assert_eq!(param_u64(&p, "columns", 2).unwrap(), 2);
        assert_eq!(param_str(&p, "text").unwrap(), "한글");
    }

    #[test]
    fn bad_parameters_are_reported() {
        assert!(parse_params("[1]").unwrap_err().contains("JSON object"));
        assert!(parse_params("{").unwrap_err().contains("invalid JSON"));
        let p = parse_params(r#"{"rows": "x"}"#).unwrap();
        assert!(param_u64(&p, "rows", 1).unwrap_err().contains("`rows`"));
        assert!(param_str(&p, "text").unwrap_err().contains("`text`"));
    }

    #[test]
    fn typed_round_trip() {
        let s = to_json(&vec![1u32, 2]).unwrap();
        assert_eq!(s, "[1,2]");
        let v: Vec<u32> = from_json(&s).unwrap();
        assert_eq!(v, vec![1, 2]);
        assert!(from_json::<Vec<u32>>("x").is_err());
    }
}
