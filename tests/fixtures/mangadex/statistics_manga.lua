-- MangaDex API response sample (trimmed), captured 2026-11-28 for tests.
-- json_null stands for JSON null (the decoder's null sentinel).
local json_null = ...
return {
  result = "ok",
  statistics = {
    ["a77742b1-befd-49a4-bff5-1ad4e6b0ef7b"] = {
      comments = {
        threadId = 76734,
        repliesCount = 790
      },
      follows = 202997,
      rating = {
        average = 9.2256,
        bayesian = 9.220897362143017
      },
      unavailableChaptersCount = 0
    },
    ["aa6c76f7-5f5f-46b6-a800-911145f81b9b"] = {
      comments = {
        threadId = 11565,
        repliesCount = 878
      },
      follows = 247459,
      rating = {
        average = 9.1633,
        bayesian = 9.159231980197333
      },
      unavailableChaptersCount = 984
    }
  }
}
