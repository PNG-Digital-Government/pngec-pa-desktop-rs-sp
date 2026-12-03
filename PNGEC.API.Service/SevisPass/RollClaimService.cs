using System;
using System.Collections.Generic;
using System.Data.SqlClient;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using PNGEC.API.Domain.SevisPass;

namespace PNGEC.API.Service.SevisPass
{
    /// <summary>
    /// Phase 1 Electoral Roll Lookup and Claim Confirmation Service.
    /// Queries live SQL Server Electoral Roll ([pngec-staging].[dbo].[tblRoll] by default, configurable via RollDatabase).
    /// </summary>
    public class RollClaimService : IRollClaimService
    {
        private static readonly HashSet<string> AllowedRollDatabases = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "pngec-staging",
            "pngec-preliminary",
            "pngec-final"
        };

        private readonly string _connectionString;
        private readonly string _rollDatabase;
        private readonly bool _claimSearchOpen;
        private readonly bool _newEnrolmentOpen;
        private readonly bool _transferOpen;
        private readonly bool _amendOpen;

        public RollClaimService(
            string connectionString,
            bool claimSearchOpen = true,
            bool newEnrolmentOpen = false,
            bool transferOpen = false,
            bool amendOpen = false,
            string rollDatabase = "pngec-staging")
        {
            _connectionString = connectionString;
            _claimSearchOpen = claimSearchOpen;
            _newEnrolmentOpen = newEnrolmentOpen;
            _transferOpen = transferOpen;
            _amendOpen = amendOpen;
            _rollDatabase = !string.IsNullOrWhiteSpace(rollDatabase) && AllowedRollDatabases.Contains(rollDatabase.Trim())
                ? rollDatabase.Trim()
                : "pngec-staging";
        }

        public ElectoralServiceStatusResponse GetServiceStatus()
        {
            return new ElectoralServiceStatusResponse
            {
                ClaimSearchOpen = _claimSearchOpen,
                NewEnrolmentOpen = _newEnrolmentOpen,
                TransferOpen = _transferOpen,
                AmendOpen = _amendOpen,
                Message = _claimSearchOpen
                    ? "Electoral Roll search and Claim service is open."
                    : "Electoral Roll search and Claim service is currently suspended.",
                CheckedAtUtc = DateTime.UtcNow
            };
        }

        public async Task<RollSearchResponse> SearchRollAsync(RollSearchRequest request)
        {
            if (!_claimSearchOpen)
            {
                return new RollSearchResponse
                {
                    MatchFound = false,
                    TotalMatches = 0,
                    Message = "Electoral Roll search is currently suspended."
                };
            }

            if (request?.Demographics == null)
            {
                return new RollSearchResponse
                {
                    MatchFound = false,
                    TotalMatches = 0,
                    Message = "Demographics payload is required."
                };
            }

            var d = request.Demographics;
            if (string.IsNullOrWhiteSpace(d.FirstName) && string.IsNullOrWhiteSpace(d.LastName))
            {
                return new RollSearchResponse
                {
                    MatchFound = false,
                    TotalMatches = 0,
                    Message = "At least firstName or lastName is required to search the Electoral Roll."
                };
            }

            if (string.IsNullOrWhiteSpace(_connectionString))
            {
                return new RollSearchResponse
                {
                    MatchFound = false,
                    TotalMatches = 0,
                    Message = "Electoral Roll service is not configured."
                };
            }

            int maxResults = request.MaxResults > 0 && request.MaxResults <= 50 ? request.MaxResults : 10;
            return await SearchDatabaseAsync(d, maxResults);
        }

        public async Task<RollClaimResponse> ConfirmClaimAsync(RollClaimRequest request)
        {
            if (!_claimSearchOpen)
            {
                return new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "SERVICE_SUSPENDED",
                    Message = "Electoral Roll claim service is currently suspended."
                };
            }

            if (request == null || string.IsNullOrWhiteSpace(request.RollRecordId) || string.IsNullOrWhiteSpace(request.SevisPassId))
            {
                return new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "INVALID_INPUT",
                    Message = "rollRecordId and sevisPassId are required."
                };
            }

            if (!request.ConfirmedByCitizen)
            {
                return new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "CONFIRMATION_REQUIRED",
                    RollRecordId = request.RollRecordId.Trim(),
                    SevisPassId = request.SevisPassId.Trim(),
                    Message = "Citizen confirmation is required before claiming an enrolment record."
                };
            }

            if (string.IsNullOrWhiteSpace(_connectionString))
            {
                return new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "ERROR",
                    Message = "Electoral Roll service is not configured."
                };
            }

            return await ConfirmDatabaseClaimAsync(request.RollRecordId.Trim(), request.SevisPassId.Trim());
        }

        private async Task<RollSearchResponse> SearchDatabaseAsync(LoraDemographicsDto input, int maxResults)
        {
            var candidates = new List<RollMatchCandidateDto>();

            try
            {
                using (var con = new SqlConnection(_connectionString))
                {
                    await con.OpenAsync();

                    string fn = (input.FirstName ?? string.Empty).Trim();
                    string ln = (input.LastName ?? string.Empty).Trim();

                    // 1. Fast exact name lookup first on 5M+ row table
                    var rows = await QueryRollCandidatesAsync(con, fn, ln, usePrefix: false);

                    // 2. Fallback to 3-char prefix lookup for spelling variations if no exact name rows found
                    if (rows.Count == 0 && (fn.Length >= 2 || ln.Length >= 2))
                    {
                        rows = await QueryRollCandidatesAsync(con, fn, ln, usePrefix: true);
                    }

                    foreach (var rec in rows)
                    {
                        var evaluated = EvaluateMatch(input, rec);
                        if (evaluated != null)
                        {
                            evaluated.AlreadyClaimed = !string.IsNullOrWhiteSpace(rec.ClaimedBySevisPassId);
                            candidates.Add(evaluated);
                        }
                    }
                }

                var ordered = candidates
                    .OrderByDescending(c => c.MatchScore)
                    .Take(maxResults)
                    .ToList();

                return new RollSearchResponse
                {
                    MatchFound = ordered.Count > 0,
                    TotalMatches = ordered.Count,
                    Message = ordered.Count > 0
                        ? $"Found {ordered.Count} matching Electoral Roll record(s)."
                        : "No matching Electoral Roll record found.",
                    Results = ordered
                };
            }
            catch (Exception ex)
            {
                Trace.TraceError($"[RollClaimService.SearchDatabaseAsync] {ex}");
                return new RollSearchResponse
                {
                    MatchFound = false,
                    TotalMatches = 0,
                    Message = "An error occurred while searching the Electoral Roll."
                };
            }
        }

        private async Task<List<RollDbRecord>> QueryRollCandidatesAsync(SqlConnection con, string fn, string ln, bool usePrefix)
        {
            var list = new List<RollDbRecord>();
            string whereClause = usePrefix
                ? @"WHERE (@FirstName = '' OR Roll.[FName] LIKE @FirstNamePattern)
                      AND (@LastName = '' OR Roll.[LName] LIKE @LastNamePattern)"
                : @"WHERE (@FirstName = '' OR Roll.[FName] = @FirstName)
                      AND (@LastName = '' OR Roll.[LName] = @LastName)";

            string sql = $@"
                SELECT TOP (50)
                    CAST(ISNULL(Roll.[RecordNo], Roll.[ElectorId]) AS NVARCHAR(50)) AS RollRecordId,
                    CAST(Roll.[ElectorId] AS NVARCHAR(50)) AS ElectorId,
                    Roll.[FName] AS FirstName,
                    Roll.[LName] AS LastName,
                    CONVERT(VARCHAR(10), Roll.[DOB], 23) AS Dob,
                    Roll.[Gender] AS Gender,
                    P.[ProvinceName] AS Province,
                    D.[DistrictName] AS District,
                    W.[WardName] AS Ward,
                    Roll.[Address] AS Address,
                    Roll.[SevisPassId] AS SevisPassId
                FROM [{_rollDatabase}].[dbo].[tblRoll] AS Roll WITH (NOLOCK)
                LEFT JOIN [geo].[tblLocations] AS L WITH (NOLOCK) ON L.[LocationId] = Roll.[LocationId]
                LEFT JOIN [geo].[tblWards] AS W WITH (NOLOCK) ON W.[WardId] = COALESCE(NULLIF(L.[WardId], 0), Roll.[WardId])
                LEFT JOIN [geo].[tblLLGs] AS LL WITH (NOLOCK) ON LL.[LLGId] = COALESCE(NULLIF(W.[LLGId], 0), Roll.[LLGId])
                LEFT JOIN [geo].[tblDistricts] AS D WITH (NOLOCK) ON D.[DistrictId] = COALESCE(NULLIF(LL.[DistrictId], 0), Roll.[DistrictId])
                LEFT JOIN [geo].[tblProvinces] AS P WITH (NOLOCK) ON P.[ProvinceId] = COALESCE(NULLIF(D.[ProvinceId], 0), Roll.[ProvinceId])
                {whereClause}";

            using (var cmd = new SqlCommand(sql, con))
            {
                cmd.CommandTimeout = 60;
                cmd.Parameters.AddWithValue("@FirstName", fn);
                cmd.Parameters.AddWithValue("@LastName", ln);
                if (usePrefix)
                {
                    string fnPrefix = fn.Length >= 3 ? fn.Substring(0, 3) + "%" : fn + "%";
                    string lnPrefix = ln.Length >= 3 ? ln.Substring(0, 3) + "%" : ln + "%";
                    cmd.Parameters.AddWithValue("@FirstNamePattern", fnPrefix);
                    cmd.Parameters.AddWithValue("@LastNamePattern", lnPrefix);
                }

                using (var reader = await cmd.ExecuteReaderAsync())
                {
                    while (await reader.ReadAsync())
                    {
                        list.Add(new RollDbRecord
                        {
                            RollRecordId = reader["RollRecordId"]?.ToString(),
                            ElectorId = reader["ElectorId"]?.ToString(),
                            FirstName = reader["FirstName"]?.ToString(),
                            LastName = reader["LastName"]?.ToString(),
                            Dob = reader["Dob"]?.ToString(),
                            Gender = reader["Gender"]?.ToString(),
                            Province = reader["Province"]?.ToString(),
                            District = reader["District"]?.ToString(),
                            Ward = reader["Ward"]?.ToString(),
                            Address = reader["Address"]?.ToString(),
                            ClaimedBySevisPassId = reader["SevisPassId"]?.ToString()
                        });
                    }
                }
            }

            return list;
        }

        private async Task<RollClaimResponse> ConfirmDatabaseClaimAsync(string rollId, string sevisPassId)
        {
            if (!long.TryParse(rollId, out long numericRollId))
            {
                return new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "NOT_FOUND",
                    RollRecordId = rollId,
                    SevisPassId = sevisPassId,
                    Message = "Electoral Roll record not found."
                };
            }

            try
            {
                using (var con = new SqlConnection(_connectionString))
                {
                    await con.OpenAsync();

                    // Index-friendly numeric lookup on RecordNo or ElectorId
                    string checkSql = $@"
                        SELECT TOP 1
                            CAST(ISNULL([RecordNo], [ElectorId]) AS NVARCHAR(50)) AS RollRecordId,
                            CAST([ElectorId] AS NVARCHAR(50)) AS ElectorId,
                            ISNULL([FName], '') + ' ' + ISNULL([LName], '') AS FullName,
                            [SevisPassId]
                        FROM [{_rollDatabase}].[dbo].[tblRoll]
                        WHERE [RecordNo] = @NumericId OR [ElectorId] = @NumericId";

                    string electorId = null;
                    string fullName = "N/A";
                    string existingSevisPassId = null;
                    bool found = false;

                    using (var checkCmd = new SqlCommand(checkSql, con))
                    {
                        checkCmd.CommandTimeout = 60;
                        checkCmd.Parameters.AddWithValue("@NumericId", numericRollId);
                        using (var reader = await checkCmd.ExecuteReaderAsync())
                        {
                            if (await reader.ReadAsync())
                            {
                                found = true;
                                electorId = reader["ElectorId"]?.ToString();
                                fullName = (reader["FullName"]?.ToString() ?? "N/A").Trim();
                                existingSevisPassId = reader["SevisPassId"]?.ToString();
                            }
                        }
                    }

                    if (!found)
                    {
                        return new RollClaimResponse
                        {
                            Success = false,
                            ClaimStatus = "NOT_FOUND",
                            RollRecordId = rollId,
                            SevisPassId = sevisPassId,
                            Message = "Electoral Roll record not found."
                        };
                    }

                    if (!string.IsNullOrWhiteSpace(existingSevisPassId))
                    {
                        await TryWriteAuditAsync(con, electorId, sevisPassId, fullName, "AlreadyClaimed", $"Already linked to {existingSevisPassId}");
                        return new RollClaimResponse
                        {
                            Success = false,
                            ClaimStatus = "ALREADY_CLAIMED",
                            RollRecordId = rollId,
                            ElectorId = electorId,
                            SevisPassId = existingSevisPassId,
                            Message = "This Electoral Roll record has already been claimed by a SevisPass account."
                        };
                    }

                    string updateSql = $@"
                        UPDATE [{_rollDatabase}].[dbo].[tblRoll]
                        SET [SevisPassId] = @SevisPassId,
                            [SevisPassStatus] = 'Claimed',
                            [SevisPassVerifiedDate] = GETUTCDATE()
                        WHERE ([RecordNo] = @NumericId OR [ElectorId] = @NumericId)
                          AND ([SevisPassId] IS NULL OR LTRIM(RTRIM([SevisPassId])) = '')";

                    using (var updateCmd = new SqlCommand(updateSql, con))
                    {
                        updateCmd.CommandTimeout = 60;
                        updateCmd.Parameters.AddWithValue("@SevisPassId", sevisPassId);
                        updateCmd.Parameters.AddWithValue("@NumericId", numericRollId);
                        int rows = await updateCmd.ExecuteNonQueryAsync();
                        if (rows == 0)
                        {
                            await TryWriteAuditAsync(con, electorId, sevisPassId, fullName, "AlreadyClaimed", "Concurrent claim blocked");
                            return new RollClaimResponse
                            {
                                Success = false,
                                ClaimStatus = "ALREADY_CLAIMED",
                                RollRecordId = rollId,
                                ElectorId = electorId,
                                SevisPassId = sevisPassId,
                                Message = "Record was claimed concurrently."
                            };
                        }
                    }

                    await TryWriteAuditAsync(con, electorId, sevisPassId, fullName, "Claimed", $"Phase 1 LORA Claim confirmed on {_rollDatabase}");

                    return new RollClaimResponse
                    {
                        Success = true,
                        ClaimStatus = "CONFIRMED",
                        RollRecordId = rollId,
                        ElectorId = electorId,
                        SevisPassId = sevisPassId,
                        ClaimedAtUtc = DateTime.UtcNow,
                        Message = "Enrolment claim confirmed and linked to SevisPass. Ready for Digital Voter ID issuance."
                    };
                }
            }
            catch (Exception ex)
            {
                Trace.TraceError($"[RollClaimService.ConfirmDatabaseClaimAsync] {ex}");
                return new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "ERROR",
                    RollRecordId = rollId,
                    SevisPassId = sevisPassId,
                    Message = "An error occurred while confirming the enrolment claim."
                };
            }
        }

        private static async Task TryWriteAuditAsync(
            SqlConnection con,
            string electorIdStr,
            string sevisPassId,
            string fullName,
            string status,
            string details)
        {
            try
            {
                long.TryParse(electorIdStr, out long electorIdVal);
                string auditSql = @"
                    IF EXISTS (SELECT 1 FROM sys.tables WHERE name = 'tblSevisPassAudit')
                    BEGIN
                        INSERT INTO [dbo].[tblSevisPassAudit]
                        ([ElectorId], [SevisPassId], [VoterFullName], [ConsentObtained], [VerificationStatus], [DiscrepancyDetails], [VerifiedByUserId], [VerifiedTimestamp])
                        VALUES
                        (@ElectorId, @SevisPassId, @FullName, 1, @Status, @Details, NULL, GETUTCDATE());
                    END";

                using (var cmd = new SqlCommand(auditSql, con))
                {
                    cmd.Parameters.AddWithValue("@ElectorId", electorIdVal > 0 ? (object)electorIdVal : DBNull.Value);
                    cmd.Parameters.AddWithValue("@SevisPassId", sevisPassId);
                    cmd.Parameters.AddWithValue("@FullName", string.IsNullOrWhiteSpace(fullName) ? "N/A" : fullName);
                    cmd.Parameters.AddWithValue("@Status", status);
                    cmd.Parameters.AddWithValue("@Details", details);
                    await cmd.ExecuteNonQueryAsync();
                }
            }
            catch (Exception ex)
            {
                Trace.TraceWarning($"[RollClaimService.TryWriteAuditAsync] Audit insert skipped: {ex.Message}");
            }
        }

        private static RollMatchCandidateDto EvaluateMatch(LoraDemographicsDto input, RollDbRecord rec)
        {
            int score = 0;
            var conflicts = new List<string>();

            bool firstExact = StringsEqual(input.FirstName, rec.FirstName);
            bool lastExact = StringsEqual(input.LastName, rec.LastName);
            bool firstFuzzy = !firstExact && IsFuzzyMatch(input.FirstName, rec.FirstName);
            bool lastFuzzy = !lastExact && IsFuzzyMatch(input.LastName, rec.LastName);

            if (!(firstExact || firstFuzzy) || !(lastExact || lastFuzzy))
            {
                return null;
            }

            score += firstExact ? 30 : 20;
            score += lastExact ? 30 : 20;

            if (firstFuzzy || lastFuzzy)
            {
                conflicts.Add("NAME_SPELLING_DIFF");
            }

            if (!string.IsNullOrWhiteSpace(input.Dob))
            {
                if (StringsEqual(input.Dob, rec.Dob))
                {
                    score += 20;
                }
                else
                {
                    conflicts.Add("DOB_MISMATCH");
                }
            }

            if (!string.IsNullOrWhiteSpace(input.Gender))
            {
                if (NormalizeGender(input.Gender) == NormalizeGender(rec.Gender))
                {
                    score += 10;
                }
                else
                {
                    conflicts.Add("GENDER_MISMATCH");
                }
            }

            if (!string.IsNullOrWhiteSpace(input.Province))
            {
                if (StringsEqual(input.Province, rec.Province))
                {
                    score += 5;
                }
                else
                {
                    conflicts.Add("PROVINCE_DIFF");
                }
            }

            if (!string.IsNullOrWhiteSpace(input.District))
            {
                if (StringsEqual(input.District, rec.District))
                {
                    score += 5;
                }
                else
                {
                    conflicts.Add("DISTRICT_DIFF");
                }
            }

            if (!string.IsNullOrWhiteSpace(input.Address) && !string.IsNullOrWhiteSpace(rec.Address) && !StringsEqual(input.Address, rec.Address))
            {
                conflicts.Add("ADDRESS_DIFF");
            }

            bool isExact = firstExact && lastExact && !conflicts.Contains("DOB_MISMATCH") && !conflicts.Contains("GENDER_MISMATCH");

            return new RollMatchCandidateDto
            {
                RollRecordId = rec.RollRecordId,
                ElectorId = rec.ElectorId,
                FirstName = rec.FirstName,
                LastName = rec.LastName,
                Dob = rec.Dob,
                Gender = rec.Gender,
                Province = rec.Province,
                District = rec.District,
                Ward = rec.Ward,
                Address = rec.Address,
                MatchType = isExact ? "EXACT" : "PARTIAL",
                MatchScore = Math.Min(100, score),
                Conflicts = conflicts
            };
        }

        private static bool StringsEqual(string a, string b)
        {
            return string.Equals((a ?? string.Empty).Trim(), (b ?? string.Empty).Trim(), StringComparison.OrdinalIgnoreCase);
        }

        private static string NormalizeGender(string gender)
        {
            string g = (gender ?? string.Empty).Trim().ToUpperInvariant();
            if (g == "M" || g == "MALE") return "M";
            if (g == "F" || g == "FEMALE") return "F";
            return g;
        }

        private static bool IsFuzzyMatch(string a, string b)
        {
            string s1 = (a ?? string.Empty).Trim().ToLowerInvariant();
            string s2 = (b ?? string.Empty).Trim().ToLowerInvariant();
            if (string.IsNullOrEmpty(s1) || string.IsNullOrEmpty(s2)) return false;
            if (s1 == s2) return true;
            return LevenshteinDistance(s1, s2) <= 2;
        }

        private static int LevenshteinDistance(string s, string t)
        {
            int n = s.Length;
            int m = t.Length;
            int[,] d = new int[n + 1, m + 1];

            for (int i = 0; i <= n; i++) d[i, 0] = i;
            for (int j = 0; j <= m; j++) d[0, j] = j;

            for (int i = 1; i <= n; i++)
            {
                for (int j = 1; j <= m; j++)
                {
                    int cost = (t[j - 1] == s[i - 1]) ? 0 : 1;
                    d[i, j] = Math.Min(
                        Math.Min(d[i - 1, j] + 1, d[i, j - 1] + 1),
                        d[i - 1, j - 1] + cost);
                }
            }
            return d[n, m];
        }

        private class RollDbRecord
        {
            public string RollRecordId { get; set; }
            public string ElectorId { get; set; }
            public string FirstName { get; set; }
            public string LastName { get; set; }
            public string Dob { get; set; }
            public string Gender { get; set; }
            public string Province { get; set; }
            public string District { get; set; }
            public string Ward { get; set; }
            public string Address { get; set; }
            public string ClaimedBySevisPassId { get; set; }
        }
    }
}
