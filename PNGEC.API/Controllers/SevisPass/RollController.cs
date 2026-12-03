using System;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Configuration;
using PNGEC.API.Domain.SevisPass;
using PNGEC.API.Service.SevisPass;

namespace PNGEC.API.Controllers.SevisPass
{
    /// <summary>
    /// Phase 1 Electoral Roll Lookup and Claim Confirmation API (LORA -> PNGEC).
    /// </summary>
    [Route("api/v1/[controller]")]
    [ApiController]
    public class RollController : ControllerBase
    {
        private readonly IRollClaimService _rollClaimService;
        private readonly IConfiguration _configuration;

        public RollController(IRollClaimService rollClaimService, IConfiguration configuration)
        {
            _rollClaimService = rollClaimService;
            _configuration = configuration;
        }

        /// <summary>
        /// Returns current Electoral Service availability flags per Organic Law / PNGEC configuration.
        /// </summary>
        [HttpGet("service-status")]
        public IActionResult GetServiceStatus()
        {
            if (!IsAuthorizedLoraCaller())
            {
                return Unauthorized(new { success = false, message = "Invalid or missing X-Api-Key." });
            }

            return Ok(_rollClaimService.GetServiceStatus());
        }

        /// <summary>
        /// Searches the Electoral Roll using the 12 demographic fields passed by LORA.
        /// </summary>
        [HttpPost("search")]
        public async Task<IActionResult> Search([FromBody] RollSearchRequest request)
        {
            if (!IsAuthorizedLoraCaller())
            {
                return Unauthorized(new { success = false, message = "Invalid or missing X-Api-Key." });
            }

            if (request == null || request.Demographics == null)
            {
                return BadRequest(new RollSearchResponse
                {
                    MatchFound = false,
                    TotalMatches = 0,
                    Message = "Request body with 'demographics' object is required."
                });
            }

            var result = await _rollClaimService.SearchRollAsync(request);
            return Ok(result);
        }

        /// <summary>
        /// Confirms an existing voter's enrolment claim and links their SevisPassId before Digital Voter ID issuance.
        /// </summary>
        [HttpPost("claim")]
        public async Task<IActionResult> Claim([FromBody] RollClaimRequest request)
        {
            if (!IsAuthorizedLoraCaller())
            {
                return Unauthorized(new { success = false, message = "Invalid or missing X-Api-Key." });
            }

            if (request == null)
            {
                return BadRequest(new RollClaimResponse
                {
                    Success = false,
                    ClaimStatus = "INVALID_INPUT",
                    Message = "Request body is required."
                });
            }

            var result = await _rollClaimService.ConfirmClaimAsync(request);
            if (!result.Success && result.ClaimStatus == "ALREADY_CLAIMED")
            {
                return Conflict(result);
            }
            if (!result.Success && result.ClaimStatus == "NOT_FOUND")
            {
                return NotFound(result);
            }
            if (!result.Success && (result.ClaimStatus == "INVALID_INPUT" || result.ClaimStatus == "CONFIRMATION_REQUIRED"))
            {
                return BadRequest(result);
            }

            return Ok(result);
        }

        private bool IsAuthorizedLoraCaller()
        {
            string expectedKey = Environment.GetEnvironmentVariable("LORA_API_KEY")
                ?? _configuration?["SevisPassSettings:LoraApiKey"];

            // If no API key is configured (e.g. local sandbox dev), allow request
            if (string.IsNullOrWhiteSpace(expectedKey))
            {
                return true;
            }

            string providedKey = Request.Headers["X-Api-Key"].ToString();
            return string.Equals(providedKey, expectedKey, StringComparison.Ordinal);
        }
    }
}
