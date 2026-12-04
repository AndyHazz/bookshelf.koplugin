-- MangaDex API response sample (trimmed), captured 2026-11-28 for tests.
-- json_null stands for JSON null (the decoder's null sentinel).
local json_null = ...
return {
  result = "error",
  errors = {
    {
      id = "66ea0c0a-57e0-511f-ac93-2bf035798648",
      status = 400,
      title = "bad_request_http_exception",
      detail = "Result window is too large, from + size must be less than or equal to: [10000] but was [10005]. See the scroll api for a more efficient way to request large data sets. This limit can be set by changing the [index.max_result_window] index level setting. [reason: all shards failed]",
      context = json_null
    }
  }
}
