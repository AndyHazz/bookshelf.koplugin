-- MangaDex API response sample (trimmed), captured 2026-11-28 for tests.
-- json_null stands for JSON null (the decoder's null sentinel).
local json_null = ...
return {
  result = "ok",
  response = "collection",
  data = {
    {
      id = "c681cc53-e596-45ac-854e-0eb43fafb0aa",
      type = "cover_art",
      attributes = {
        volume = "1",
        fileName = "84eb80c2-4cbe-4fc8-a3e0-b24bf8136473.jpg",
        locale = "pl",
        createdAt = "2024-08-16T14:30:36+00:00",
        updatedAt = "2024-08-16T14:30:36+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "28c8e7fa-a890-4d22-9071-e86af33afd8a",
          type = "user"
        }
      }
    },
    {
      id = "d3714b03-1b44-42ae-a81d-84a134a35b73",
      type = "cover_art",
      attributes = {
        volume = "1",
        fileName = "c09db588-bac1-4f6d-a5ec-73e890f4613e.jpg",
        locale = "fr",
        createdAt = "2024-05-03T12:39:10+00:00",
        updatedAt = "2024-05-03T12:39:10+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "a28f4afe-22be-4fc1-a46a-16a50970a464",
          type = "user"
        }
      }
    },
    {
      id = "6b3be914-4604-4705-a13d-d641fa5f1977",
      type = "cover_art",
      attributes = {
        volume = "1",
        fileName = "5683da85-8f52-4b85-8818-94f8cc24b0d1.jpg",
        locale = "en",
        createdAt = "2022-03-09T17:09:11+00:00",
        updatedAt = "2022-03-09T17:09:11+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "35eef282-bd5f-46da-a230-a86057dbb3ea",
          type = "user"
        }
      }
    },
    {
      id = "be432992-2a06-4f00-8540-1d1d4e0abc42",
      type = "cover_art",
      attributes = {
        volume = "1",
        fileName = "5972847b-e0a4-4346-8dd6-8f06839ee1a7.jpg",
        locale = "ja",
        createdAt = "2021-05-23T06:33:14+00:00",
        updatedAt = "2021-05-23T06:33:14+00:00",
        version = 2
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "f8cc4f8a-e596-4618-ab05-ef6572980bbf",
          type = "user"
        }
      }
    },
    {
      id = "fb099ca3-7f37-48a0-b2e5-fa5899565893",
      type = "cover_art",
      attributes = {
        volume = "2",
        fileName = "df0d4573-b26d-467f-8c3c-4aacb5757c56.jpg",
        locale = "fr",
        createdAt = "2024-05-03T12:39:09+00:00",
        updatedAt = "2024-05-03T12:39:09+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "a28f4afe-22be-4fc1-a46a-16a50970a464",
          type = "user"
        }
      }
    },
    {
      id = "72f5a422-cfb2-4c6b-8a5a-8918f94ec73b",
      type = "cover_art",
      attributes = {
        volume = "2",
        fileName = "22b579ef-1f97-462c-8483-31a6d26a4ee3.jpg",
        locale = "en",
        createdAt = "2022-03-09T17:09:11+00:00",
        updatedAt = "2022-03-09T17:09:11+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "35eef282-bd5f-46da-a230-a86057dbb3ea",
          type = "user"
        }
      }
    },
    {
      id = "4460cdd7-17a0-42e7-b90d-5d8068a5eef7",
      type = "cover_art",
      attributes = {
        volume = "2",
        fileName = "03a38d35-df99-467d-89b5-5d56ad0e3ee5.jpg",
        locale = "ja",
        createdAt = "2022-01-26T18:21:03+00:00",
        updatedAt = "2022-01-26T18:21:03+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "01642be8-72b8-48ae-9199-d8c747946ca5",
          type = "user"
        }
      }
    },
    {
      id = "14cfda88-ebdf-4453-95bc-4a22532f8ab7",
      type = "cover_art",
      attributes = {
        volume = "3",
        fileName = "c2e4f2f4-df56-455d-ac5d-9894ddbd3aba.jpg",
        locale = "fr",
        createdAt = "2024-05-03T12:39:10+00:00",
        updatedAt = "2024-05-03T12:39:10+00:00",
        version = 1
      },
      relationships = {
        {
          id = "aa6c76f7-5f5f-46b6-a800-911145f81b9b",
          type = "manga"
        },
        {
          id = "a28f4afe-22be-4fc1-a46a-16a50970a464",
          type = "user"
        }
      }
    }
  },
  limit = 20,
  offset = 0,
  total = 44
}
