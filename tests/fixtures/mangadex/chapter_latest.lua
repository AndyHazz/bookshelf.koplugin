-- MangaDex API response sample (trimmed), captured 2026-11-28 for tests.
-- json_null stands for JSON null (the decoder's null sentinel).
local json_null = ...
return {
  result = "ok",
  response = "collection",
  data = {
    {
      id = "be64bb80-5485-4d13-b695-02661213920b",
      type = "chapter",
      attributes = {
        volume = json_null,
        chapter = "64",
        title = json_null,
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2026-11-28T00:17:39+00:00",
        readableAt = "2026-11-28T00:17:39+00:00",
        createdAt = "2026-11-28T00:17:39+00:00",
        updatedAt = "2026-11-28T00:18:02+00:00",
        version = 3,
        pages = 20
      },
      relationships = {
        {
          id = "3af6c542-ebe4-43ff-8016-ed6866fb5020",
          type = "scanlation_group",
          attributes = {
            name = "Kiti Scans",
            locked = true,
            focusedLanguages = {},
            official = false,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2025-10-31T16:44:41+00:00",
            updatedAt = "2025-11-10T03:55:02+00:00",
            version = 3
          }
        },
        {
          id = "3f161fa4-ddee-4d40-8fbb-9e2f3cce2287",
          type = "manga",
          attributes = {
            title = {
              ["ja-ro"] = "Dream⭐︎Jumbo⭐︎Girl"
            },
            altTitles = {
              {
                ja = "ドリーム☆ジャンボ☆ガール"
              },
              {
                en = "Dream⭐︎Jumbo⭐︎Girl"
              },
              {
                en = "Dream Jumbo Girl"
              },
              {
                ru = "Дрим⭐︎Джамбо⭐︎Гёрл"
              },
              {
                en = "Jackpot Girls"
              }
            },
            isLocked = false,
            links = {
              al = "187665",
              ap = "dream-jumbo-girl",
              bl = "1953977",
              bw = "series/540317",
              kt = "75593",
              mu = "jwy83uf",
              amz = "https://www.amazon.co.jp/dp/B0G5JTXF6D",
              cdj = "https://www.cdjapan.co.jp/product/NEOBK-3114155",
              ebj = "https://ebookjapan.yahoo.co.jp/books/914728",
              mal = "182230",
              raw = "https://pocket.shonenmagazine.com/title/02758/"
            },
            officialLinks = json_null,
            originalLanguage = "ja",
            lastVolume = "",
            lastChapter = "",
            publicationDemographic = "shounen",
            status = "ongoing",
            year = 2025,
            contentRating = "suggestive",
            tags = {
              {
                id = "4d32cc48-9f00-4cca-9b5a-a839f0764984",
                type = "tag",
                attributes = {
                  name = {
                    en = "Comedy"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "a3c67850-4684-404e-9b7f-c69850ee5da6",
                type = "tag",
                attributes = {
                  name = {
                    en = "Girls' Love"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "e5301a23-ebd9-49dd-a0cb-2add944c7fe9",
                type = "tag",
                attributes = {
                  name = {
                    en = "Slice of Life"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              }
            },
            state = "published",
            chapterNumbersResetOnNewVolume = false,
            createdAt = "2025-05-27T16:07:33+00:00",
            updatedAt = "2026-10-29T03:35:26+00:00",
            version = 30,
            availableTranslatedLanguages = {
              "en",
              "es-la",
              "vi",
              "ru"
            },
            latestUploadedChapter = "be64bb80-5485-4d13-b695-02661213920b"
          }
        },
        {
          id = "9e8ee171-81e3-451c-8b69-1aa49b019623",
          type = "user"
        }
      }
    },
    {
      id = "65e6689e-6551-4fb6-8120-85610496b42b",
      type = "chapter",
      attributes = {
        volume = json_null,
        chapter = "333",
        title = "Concerto Squad VS. Rainwalker Squad",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2026-11-28T00:00:00+00:00",
        readableAt = "2026-11-28T00:00:00+00:00",
        createdAt = "2026-11-25T04:52:43+00:00",
        updatedAt = "2026-11-25T04:54:23+00:00",
        version = 3,
        pages = 59
      },
      relationships = {
        {
          id = "02e25477-c8d7-4e73-b9c5-580c482745eb",
          type = "scanlation_group",
          attributes = {
            name = "Mao Scans",
            locked = true,
            focusedLanguages = {},
            official = false,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2026-05-23T22:20:25+00:00",
            updatedAt = "2026-09-18T20:17:30+00:00",
            version = 6
          }
        },
        {
          id = "65208a20-4253-42c8-b0e7-56524bbe795b",
          type = "manga",
          attributes = {
            title = {
              ["zh-ro"] = "Xīngjiǎ Húnjiàng Zhuàn"
            },
            altTitles = {
              {
                en = "Legend of Star General"
              },
              {
                zh = "星甲魂将传"
              },
              {
                vi = "Tinh Giáp Hồn Tướng"
              },
              {
                en = "Star Armor Soul Will Pass"
              }
            },
            isLocked = false,
            links = {
              al = "160500",
              mu = "khs3j47",
              raw = "https://ac.qq.com/Comic/comicInfo/id/651472"
            },
            officialLinks = json_null,
            originalLanguage = "zh",
            lastVolume = "",
            lastChapter = "",
            publicationDemographic = "shounen",
            status = "ongoing",
            year = 2021,
            contentRating = "safe",
            tags = {
              {
                id = "256c8bd9-4904-4360-bf4f-508a76d67183",
                type = "tag",
                attributes = {
                  name = {
                    en = "Sci-Fi"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "292e862b-2d17-4062-90a2-0356caa4ae27",
                type = "tag",
                attributes = {
                  name = {
                    en = "Time Travel"
                  },
                  group = "theme",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "391b0423-d847-456f-aff0-8b0cfc03066b",
                type = "tag",
                attributes = {
                  name = {
                    en = "Action"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "3e2b8dae-350e-4ab8-a8ce-016e844b9f0d",
                type = "tag",
                attributes = {
                  name = {
                    en = "Long Strip"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "50880a9d-5440-4732-9afb-8f457127e836",
                type = "tag",
                attributes = {
                  name = {
                    en = "Mecha"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "b9af3a63-f058-46de-a9a0-e0c13906197a",
                type = "tag",
                attributes = {
                  name = {
                    en = "Drama"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "e197df38-d0e7-43b5-9b09-2842d0c326dd",
                type = "tag",
                attributes = {
                  name = {
                    en = "Web Comic"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "f5ba408b-0e7a-484d-8d49-4e9125ac96de",
                type = "tag",
                attributes = {
                  name = {
                    en = "Full Color"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              }
            },
            state = "published",
            chapterNumbersResetOnNewVolume = false,
            createdAt = "2021-12-11T19:53:08+00:00",
            updatedAt = "2026-11-03T00:04:52+00:00",
            version = 12,
            availableTranslatedLanguages = {
              "en",
              "pt-br",
              "id"
            },
            latestUploadedChapter = "46748cb7-824a-4a95-84e2-3ccf5bff7f9f"
          }
        },
        {
          id = "3b3e6e4f-6622-4520-834e-7661ccd99006",
          type = "user"
        }
      }
    },
    {
      id = "46748cb7-824a-4a95-84e2-3ccf5bff7f9f",
      type = "chapter",
      attributes = {
        volume = json_null,
        chapter = "334",
        title = "Enemies on All Sides, and the Situation Keeps Changing",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2026-11-28T00:00:00+00:00",
        readableAt = "2026-11-28T00:00:00+00:00",
        createdAt = "2026-11-25T04:53:30+00:00",
        updatedAt = "2026-11-25T04:55:32+00:00",
        version = 3,
        pages = 58
      },
      relationships = {
        {
          id = "02e25477-c8d7-4e73-b9c5-580c482745eb",
          type = "scanlation_group",
          attributes = {
            name = "Mao Scans",
            locked = true,
            focusedLanguages = {},
            official = false,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2026-05-23T22:20:25+00:00",
            updatedAt = "2026-09-18T20:17:30+00:00",
            version = 6
          }
        },
        {
          id = "65208a20-4253-42c8-b0e7-56524bbe795b",
          type = "manga",
          attributes = {
            title = {
              ["zh-ro"] = "Xīngjiǎ Húnjiàng Zhuàn"
            },
            altTitles = {
              {
                en = "Legend of Star General"
              },
              {
                zh = "星甲魂将传"
              },
              {
                vi = "Tinh Giáp Hồn Tướng"
              },
              {
                en = "Star Armor Soul Will Pass"
              }
            },
            isLocked = false,
            links = {
              al = "160500",
              mu = "khs3j47",
              raw = "https://ac.qq.com/Comic/comicInfo/id/651472"
            },
            officialLinks = json_null,
            originalLanguage = "zh",
            lastVolume = "",
            lastChapter = "",
            publicationDemographic = "shounen",
            status = "ongoing",
            year = 2021,
            contentRating = "safe",
            tags = {
              {
                id = "256c8bd9-4904-4360-bf4f-508a76d67183",
                type = "tag",
                attributes = {
                  name = {
                    en = "Sci-Fi"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "292e862b-2d17-4062-90a2-0356caa4ae27",
                type = "tag",
                attributes = {
                  name = {
                    en = "Time Travel"
                  },
                  group = "theme",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "391b0423-d847-456f-aff0-8b0cfc03066b",
                type = "tag",
                attributes = {
                  name = {
                    en = "Action"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "3e2b8dae-350e-4ab8-a8ce-016e844b9f0d",
                type = "tag",
                attributes = {
                  name = {
                    en = "Long Strip"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "50880a9d-5440-4732-9afb-8f457127e836",
                type = "tag",
                attributes = {
                  name = {
                    en = "Mecha"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "b9af3a63-f058-46de-a9a0-e0c13906197a",
                type = "tag",
                attributes = {
                  name = {
                    en = "Drama"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "e197df38-d0e7-43b5-9b09-2842d0c326dd",
                type = "tag",
                attributes = {
                  name = {
                    en = "Web Comic"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "f5ba408b-0e7a-484d-8d49-4e9125ac96de",
                type = "tag",
                attributes = {
                  name = {
                    en = "Full Color"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              }
            },
            state = "published",
            chapterNumbersResetOnNewVolume = false,
            createdAt = "2021-12-11T19:53:08+00:00",
            updatedAt = "2026-11-03T00:04:52+00:00",
            version = 12,
            availableTranslatedLanguages = {
              "en",
              "pt-br",
              "id"
            },
            latestUploadedChapter = "46748cb7-824a-4a95-84e2-3ccf5bff7f9f"
          }
        },
        {
          id = "3b3e6e4f-6622-4520-834e-7661ccd99006",
          type = "user"
        }
      }
    },
    {
      id = "dc4978cd-a879-4539-99dc-96d396741355",
      type = "chapter",
      attributes = {
        volume = json_null,
        chapter = "335",
        title = "\"Mech Soul\" — End of the Southern Wasteland Arc",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2026-11-28T00:00:00+00:00",
        readableAt = "2026-11-28T00:00:00+00:00",
        createdAt = "2026-11-25T18:10:20+00:00",
        updatedAt = "2026-11-25T18:11:39+00:00",
        version = 3,
        pages = 71
      },
      relationships = {
        {
          id = "02e25477-c8d7-4e73-b9c5-580c482745eb",
          type = "scanlation_group",
          attributes = {
            name = "Mao Scans",
            locked = true,
            focusedLanguages = {},
            official = false,
            verified = false,
            inactive = false,
            publishDelay = json_null,
            exLicensed = false,
            createdAt = "2026-05-23T22:20:25+00:00",
            updatedAt = "2026-09-18T20:17:30+00:00",
            version = 6
          }
        },
        {
          id = "65208a20-4253-42c8-b0e7-56524bbe795b",
          type = "manga",
          attributes = {
            title = {
              ["zh-ro"] = "Xīngjiǎ Húnjiàng Zhuàn"
            },
            altTitles = {
              {
                en = "Legend of Star General"
              },
              {
                zh = "星甲魂将传"
              },
              {
                vi = "Tinh Giáp Hồn Tướng"
              },
              {
                en = "Star Armor Soul Will Pass"
              }
            },
            isLocked = false,
            links = {
              al = "160500",
              mu = "khs3j47",
              raw = "https://ac.qq.com/Comic/comicInfo/id/651472"
            },
            officialLinks = json_null,
            originalLanguage = "zh",
            lastVolume = "",
            lastChapter = "",
            publicationDemographic = "shounen",
            status = "ongoing",
            year = 2021,
            contentRating = "safe",
            tags = {
              {
                id = "256c8bd9-4904-4360-bf4f-508a76d67183",
                type = "tag",
                attributes = {
                  name = {
                    en = "Sci-Fi"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "292e862b-2d17-4062-90a2-0356caa4ae27",
                type = "tag",
                attributes = {
                  name = {
                    en = "Time Travel"
                  },
                  group = "theme",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "391b0423-d847-456f-aff0-8b0cfc03066b",
                type = "tag",
                attributes = {
                  name = {
                    en = "Action"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "3e2b8dae-350e-4ab8-a8ce-016e844b9f0d",
                type = "tag",
                attributes = {
                  name = {
                    en = "Long Strip"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "50880a9d-5440-4732-9afb-8f457127e836",
                type = "tag",
                attributes = {
                  name = {
                    en = "Mecha"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "b9af3a63-f058-46de-a9a0-e0c13906197a",
                type = "tag",
                attributes = {
                  name = {
                    en = "Drama"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "e197df38-d0e7-43b5-9b09-2842d0c326dd",
                type = "tag",
                attributes = {
                  name = {
                    en = "Web Comic"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "f5ba408b-0e7a-484d-8d49-4e9125ac96de",
                type = "tag",
                attributes = {
                  name = {
                    en = "Full Color"
                  },
                  group = "format",
                  version = 1
                },
                relationships = {}
              }
            },
            state = "published",
            chapterNumbersResetOnNewVolume = false,
            createdAt = "2021-12-11T19:53:08+00:00",
            updatedAt = "2026-11-03T00:04:52+00:00",
            version = 12,
            availableTranslatedLanguages = {
              "en",
              "pt-br",
              "id"
            },
            latestUploadedChapter = "46748cb7-824a-4a95-84e2-3ccf5bff7f9f"
          }
        },
        {
          id = "3b3e6e4f-6622-4520-834e-7661ccd99006",
          type = "user"
        }
      }
    },
    {
      id = "a2196173-1755-44d8-bb1f-d461dbce0b1d",
      type = "chapter",
      attributes = {
        volume = "2",
        chapter = "12",
        title = "Kiss",
        translatedLanguage = "en",
        externalUrl = json_null,
        isUnavailable = false,
        publishAt = "2026-11-27T23:56:47+00:00",
        readableAt = "2026-11-27T23:56:47+00:00",
        createdAt = "2026-11-27T23:56:46+00:00",
        updatedAt = "2026-11-27T23:57:35+00:00",
        version = 3,
        pages = 14
      },
      relationships = {
        {
          id = "c326cbf9-c81b-4ff5-9d77-dc549437fd4e",
          type = "manga",
          attributes = {
            title = {
              ["ja-ro"] = "Kimi ni Somaru Monochrome"
            },
            altTitles = {
              {
                ja = "君に染まるモノクローム"
              }
            },
            isLocked = false,
            links = {
              al = "139008",
              ap = "kimi-ni-somaru-monochrome",
              bl = "20040444",
              bw = "series/333037",
              amz = "https://www.amazon.co.jp/dp/B09Y54NJWW",
              ebj = "https://ebookjapan.yahoo.co.jp/books/674310/",
              mal = "141024",
              raw = "https://cycomi.com/fw/cycomibrowser/chapter/title/166"
            },
            officialLinks = json_null,
            originalLanguage = "ja",
            lastVolume = "5",
            lastChapter = "73",
            publicationDemographic = "seinen",
            status = "completed",
            year = 2021,
            contentRating = "suggestive",
            tags = {
              {
                id = "423e2eae-a7a2-4a8b-ac03-a8351462d71d",
                type = "tag",
                attributes = {
                  name = {
                    en = "Romance"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "4d32cc48-9f00-4cca-9b5a-a839f0764984",
                type = "tag",
                attributes = {
                  name = {
                    en = "Comedy"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "b9af3a63-f058-46de-a9a0-e0c13906197a",
                type = "tag",
                attributes = {
                  name = {
                    en = "Drama"
                  },
                  group = "genre",
                  version = 1
                },
                relationships = {}
              },
              {
                id = "caaa44eb-cd40-4177-b930-79d3ef2afe87",
                type = "tag",
                attributes = {
                  name = {
                    en = "School Life"
                  },
                  group = "theme",
                  version = 1
                },
                relationships = {}
              }
            },
            state = "published",
            chapterNumbersResetOnNewVolume = false,
            createdAt = "2022-04-14T01:23:33+00:00",
            updatedAt = "2026-04-13T20:05:52+00:00",
            version = 18,
            availableTranslatedLanguages = {
              "pt-br",
              "en",
              "es-la"
            },
            latestUploadedChapter = "a2196173-1755-44d8-bb1f-d461dbce0b1d"
          }
        },
        {
          id = "627008f1-0b6f-4736-99ab-fec5650a9818",
          type = "user"
        }
      }
    }
  },
  limit = 5,
  offset = 0,
  total = 734105
}
