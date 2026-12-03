using System;
using System.Collections.Generic;

namespace PNGEC.API.Domain.SevisPass
{
    /// <summary>
    /// Demographic attributes passed from LORA / SevisPass to PNGEC Electoral Roll Lookup API.
    /// </summary>
    public class LoraDemographicsDto
    {
        public string FirstName { get; set; }
        public string LastName { get; set; }
        public string Phone { get; set; }
        public string Email { get; set; }
        public string Gender { get; set; }
        public string Dob { get; set; }
        public string Address { get; set; }
        public string Title { get; set; }
        public string Nationality { get; set; }
        public string MaritalStatus { get; set; }
        public string Province { get; set; }
        public string District { get; set; }
    }

    /// <summary>
    /// Phase 1 Electoral Roll Search Request (LORA -> PNGEC).
    /// </summary>
    public class RollSearchRequest
    {
        public LoraDemographicsDto Demographics { get; set; }
        public int MaxResults { get; set; } = 10;
    }

    /// <summary>
    /// Individual matching Electoral Roll candidate returned to LORA for citizen confirmation.
    /// </summary>
    public class RollMatchCandidateDto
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
        public string MatchType { get; set; } // EXACT or PARTIAL
        public int MatchScore { get; set; }   // 0 - 100
        public List<string> Conflicts { get; set; } = new List<string>();
        public bool AlreadyClaimed { get; set; }
    }

    /// <summary>
    /// Phase 1 Electoral Roll Search Response (PNGEC -> LORA).
    /// </summary>
    public class RollSearchResponse
    {
        public bool MatchFound { get; set; }
        public int TotalMatches { get; set; }
        public string Message { get; set; }
        public List<RollMatchCandidateDto> Results { get; set; } = new List<RollMatchCandidateDto>();
    }

    /// <summary>
    /// Phase 1 Claim Confirmation Request (LORA -> PNGEC) after citizen confirms enrolment.
    /// </summary>
    public class RollClaimRequest
    {
        public string RollRecordId { get; set; }
        public string SevisPassId { get; set; }
        public bool ConfirmedByCitizen { get; set; }
    }

    /// <summary>
    /// Phase 1 Claim Confirmation Response (PNGEC -> LORA).
    /// </summary>
    public class RollClaimResponse
    {
        public bool Success { get; set; }
        public string ClaimStatus { get; set; } // CONFIRMED, ALREADY_CLAIMED, NOT_FOUND, CONFIRMATION_REQUIRED, INVALID_INPUT
        public string RollRecordId { get; set; }
        public string ElectorId { get; set; }
        public string SevisPassId { get; set; }
        public DateTime? ClaimedAtUtc { get; set; }
        public string Message { get; set; }
    }

    /// <summary>
    /// Electoral Service availability flags per Organic Law / PNGEC configuration (PDF Step 1).
    /// </summary>
    public class ElectoralServiceStatusResponse
    {
        public bool ClaimSearchOpen { get; set; }
        public bool NewEnrolmentOpen { get; set; }
        public bool TransferOpen { get; set; }
        public bool AmendOpen { get; set; }
        public string Message { get; set; }
        public DateTime CheckedAtUtc { get; set; }
    }
}
