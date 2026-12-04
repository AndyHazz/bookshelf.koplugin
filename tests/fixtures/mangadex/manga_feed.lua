-- MangaDex API response sample (trimmed), captured 2026-11-28 for tests.
-- json_null stands for JSON null (the decoder's null sentinel).
local json_null = ...
return {
  result = "ok",
  response = "collection",
  data = {
    {
      id = "6f2b5712-2461-48fd-a519-c2c9cb93f0b1",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "1",
        title = json_null,
        translatedLanguage = "en",
        externalUrl = "https://viz.com/shonenjump/-/chapter/17489",
        isUnavailable = false,
        publishAt = "2024-05-01T15:29:06+00:00",
        readableAt = "2024-05-01T15:29:06+00:00",
        createdAt = "2024-05-01T15:29:06+00:00",
        updatedAt = "2024-05-01T15:29:06+00:00",
        version = 2,
        pages = 0
      },
      relationships = {
        {
          id = "a38fc704-90ab-452f-9336-59d84997a9ce",
          type = "scanlation_group",
          attributes = {
            name = "Viz Manga (Anglosphere Only)",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2026-08-30T13:29:57+00:00",
            version = 11
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "a59b7d15-50f0-4534-b7e1-e8f1e0db8695",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "1",
        title = "Dog & Chainsaw",
        translatedLanguage = "en",
        externalUrl = "https://mangaplus.shueisha.co.jp/viewer/1001249",
        isUnavailable = false,
        publishAt = "2025-11-05T01:10:05+00:00",
        readableAt = "2025-11-05T01:10:05+00:00",
        createdAt = "2025-11-05T01:10:05+00:00",
        updatedAt = "2026-09-01T08:48:05+00:00",
        version = 5,
        pages = 0
      },
      relationships = {
        {
          id = "4f1de6a2-f0c5-4ac5-bce5-02c7dbb67deb",
          type = "scanlation_group",
          attributes = {
            name = "MangaPlus",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2024-01-21T15:33:18+00:00",
            version = 12
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "73af4d8d-1532-4a72-b1b9-8f4e5cd295c9",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "1",
        title = "A Dog and a Chainsaw",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2020-06-30T00:05:51+00:00",
        readableAt = "2020-06-30T00:05:51+00:00",
        createdAt = "2020-06-30T00:05:51+00:00",
        updatedAt = "2020-06-30T00:05:51+00:00",
        version = 1,
        pages = 53
      },
      relationships = {
        {
          id = "9348bde7-ed3e-43e7-88c6-0edcd1debb88",
          type = "scanlation_group",
          attributes = {
            name = "Mangastream",
            locked = false,
            focusedLanguages = {
              "en"
            },
            official = false,
            verified = false,
            inactive = true,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2023-07-22T10:21:17+00:00",
            version = 2
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "f183117e-6e9a-4e3f-a4ce-08fb5d7b6021",
          type = "user"
        }
      }
    },
    {
      id = "49dfb55d-f9a3-4c05-b505-f82748f52eb0",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "2",
        title = json_null,
        translatedLanguage = "en",
        externalUrl = "https://viz.com/shonenjump/-/chapter/17495",
        isUnavailable = false,
        publishAt = "2024-05-01T15:29:09+00:00",
        readableAt = "2024-05-01T15:29:09+00:00",
        createdAt = "2024-05-01T15:29:08+00:00",
        updatedAt = "2024-05-01T15:29:09+00:00",
        version = 2,
        pages = 0
      },
      relationships = {
        {
          id = "a38fc704-90ab-452f-9336-59d84997a9ce",
          type = "scanlation_group",
          attributes = {
            name = "Viz Manga (Anglosphere Only)",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2026-08-30T13:29:57+00:00",
            version = 11
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "deea3463-a37e-46bc-bf88-4a7899c02c20",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "2",
        title = "Pochita's Whereabouts",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2020-06-30T00:06:19+00:00",
        readableAt = "2020-06-30T00:06:19+00:00",
        createdAt = "2020-06-30T00:06:19+00:00",
        updatedAt = "2020-06-30T00:06:19+00:00",
        version = 1,
        pages = 26
      },
      relationships = {
        {
          id = "9348bde7-ed3e-43e7-88c6-0edcd1debb88",
          type = "scanlation_group",
          attributes = {
            name = "Mangastream",
            locked = false,
            focusedLanguages = {
              "en"
            },
            official = false,
            verified = false,
            inactive = true,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2023-07-22T10:21:17+00:00",
            version = 2
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "f183117e-6e9a-4e3f-a4ce-08fb5d7b6021",
          type = "user"
        }
      }
    },
    {
      id = "74709f94-3298-48dc-9b2c-0f2114e1b02b",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "2",
        title = "The Place Where Pochita Is",
        translatedLanguage = "en",
        externalUrl = "https://mangaplus.shueisha.co.jp/viewer/1001250",
        isUnavailable = false,
        publishAt = "2025-11-05T01:10:08+00:00",
        readableAt = "2025-11-05T01:10:08+00:00",
        createdAt = "2025-11-05T01:10:07+00:00",
        updatedAt = "2026-09-01T09:25:55+00:00",
        version = 5,
        pages = 0
      },
      relationships = {
        {
          id = "4f1de6a2-f0c5-4ac5-bce5-02c7dbb67deb",
          type = "scanlation_group",
          attributes = {
            name = "MangaPlus",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2024-01-21T15:33:18+00:00",
            version = 12
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "139f4a2c-5b1a-4b43-9c6c-df1f26b1f5e3",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "3",
        title = "Arrival in Tokyo",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2020-06-30T00:06:48+00:00",
        readableAt = "2020-06-30T00:06:48+00:00",
        createdAt = "2020-06-30T00:06:48+00:00",
        updatedAt = "2020-06-30T00:06:48+00:00",
        version = 1,
        pages = 24
      },
      relationships = {
        {
          id = "9348bde7-ed3e-43e7-88c6-0edcd1debb88",
          type = "scanlation_group",
          attributes = {
            name = "Mangastream",
            locked = false,
            focusedLanguages = {
              "en"
            },
            official = false,
            verified = false,
            inactive = true,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2023-07-22T10:21:17+00:00",
            version = 2
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "f183117e-6e9a-4e3f-a4ce-08fb5d7b6021",
          type = "user"
        }
      }
    },
    {
      id = "419b4589-4c48-4d63-9fcc-63fa86cd87ad",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "3",
        title = json_null,
        translatedLanguage = "en",
        externalUrl = "https://viz.com/shonenjump/-/chapter/17523",
        isUnavailable = false,
        publishAt = "2024-05-01T15:29:11+00:00",
        readableAt = "2024-05-01T15:29:11+00:00",
        createdAt = "2024-05-01T15:29:11+00:00",
        updatedAt = "2024-05-01T15:29:11+00:00",
        version = 2,
        pages = 0
      },
      relationships = {
        {
          id = "a38fc704-90ab-452f-9336-59d84997a9ce",
          type = "scanlation_group",
          attributes = {
            name = "Viz Manga (Anglosphere Only)",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2026-08-30T13:29:57+00:00",
            version = 11
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "e1411d1b-57c4-436a-905d-c569b7cbed66",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "3",
        title = "Arrival in Tokyo",
        translatedLanguage = "en",
        externalUrl = "https://mangaplus.shueisha.co.jp/viewer/1001251",
        isUnavailable = false,
        publishAt = "2025-11-05T01:10:10+00:00",
        readableAt = "2025-11-05T01:10:10+00:00",
        createdAt = "2025-11-05T01:10:10+00:00",
        updatedAt = "2026-09-01T07:58:25+00:00",
        version = 5,
        pages = 0
      },
      relationships = {
        {
          id = "4f1de6a2-f0c5-4ac5-bce5-02c7dbb67deb",
          type = "scanlation_group",
          attributes = {
            name = "MangaPlus",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2024-01-21T15:33:18+00:00",
            version = 12
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "44807a16-784f-4016-872b-305f7c79d12a",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "4",
        title = "Power",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2020-06-30T00:07:08+00:00",
        readableAt = "2020-06-30T00:07:08+00:00",
        createdAt = "2020-06-30T00:07:08+00:00",
        updatedAt = "2020-06-30T00:07:08+00:00",
        version = 1,
        pages = 20
      },
      relationships = {
        {
          id = "9348bde7-ed3e-43e7-88c6-0edcd1debb88",
          type = "scanlation_group",
          attributes = {
            name = "Mangastream",
            locked = false,
            focusedLanguages = {
              "en"
            },
            official = false,
            verified = false,
            inactive = true,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2023-07-22T10:21:17+00:00",
            version = 2
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "f183117e-6e9a-4e3f-a4ce-08fb5d7b6021",
          type = "user"
        }
      }
    },
    {
      id = "e2e16c7a-173f-49ea-b7b6-17d5434f252b",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "4",
        title = "Power",
        translatedLanguage = "en",
        externalUrl = "https://mangaplus.shueisha.co.jp/viewer/1001252",
        isUnavailable = false,
        publishAt = "2026-08-26T17:47:09+00:00",
        readableAt = "2026-08-26T17:47:09+00:00",
        createdAt = "2026-08-26T17:47:09+00:00",
        updatedAt = "2026-09-01T07:54:34+00:00",
        version = 4,
        pages = 0
      },
      relationships = {
        {
          id = "4f1de6a2-f0c5-4ac5-bce5-02c7dbb67deb",
          type = "scanlation_group",
          attributes = {
            name = "MangaPlus",
            locked = true,
            focusedLanguages = {
              "en"
            },
            official = true,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2024-01-21T15:33:18+00:00",
            version = 12
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "74d95af1-7492-4fca-bc44-10c9142703e8",
          type = "user"
        }
      }
    },
    {
      id = "71acf13d-17c0-4ea2-99d5-49ffbd43da68",
      type = "chapter",
      attributes = {
        volume = "1",
        chapter = "5",
        title = "The Way to Feel Breasts",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2020-06-30T00:07:28+00:00",
        readableAt = "2020-06-30T00:07:28+00:00",
        createdAt = "2020-06-30T00:07:28+00:00",
        updatedAt = "2020-06-30T00:07:28+00:00",
        version = 1,
        pages = 20
      },
      relationships = {
        {
          id = "9348bde7-ed3e-43e7-88c6-0edcd1debb88",
          type = "scanlation_group",
          attributes = {
            name = "Mangastream",
            locked = false,
            focusedLanguages = {
              "en"
            },
            official = false,
            verified = false,
            inactive = true,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2021-04-19T21:45:59+00:00",
            updatedAt = "2023-07-22T10:21:17+00:00",
            version = 2
          }
        },
        {
          id = "a77742b1-befd-49a4-bff5-1ad4e6b0ef7b",
          type = "manga"
        },
        {
          id = "f183117e-6e9a-4e3f-a4ce-08fb5d7b6021",
          type = "user"
        }
      }
    }
  },
  limit = 40,
  offset = 0,
  total = 108,
  _note = "trimmed to 12 of limit 40; includes external (pages=0, externalUrl) and duplicate chapters"
}
