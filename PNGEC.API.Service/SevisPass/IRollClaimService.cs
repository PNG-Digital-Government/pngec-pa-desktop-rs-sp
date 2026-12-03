using System.Threading.Tasks;
using PNGEC.API.Domain.SevisPass;

namespace PNGEC.API.Service.SevisPass
{
    /// <summary>
    /// Phase 1 Electoral Roll Lookup and Claim Confirmation Service (LORA <-> PNGEC).
    /// </summary>
    public interface IRollClaimService
    {
        ElectoralServiceStatusResponse GetServiceStatus();
        Task<RollSearchResponse> SearchRollAsync(RollSearchRequest request);
        Task<RollClaimResponse> ConfirmClaimAsync(RollClaimRequest request);
    }
}
