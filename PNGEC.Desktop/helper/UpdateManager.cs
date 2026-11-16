using System;
using System.Configuration;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading.Tasks;
using System.Windows.Forms;
using Newtonsoft.Json.Linq;

namespace PNGEC.Desktop.Helper
{
    /// <summary>
    /// Phase 1 Auto-Update Manager for PNGEC Desktop Application.
    /// Checks manifest.json on the server, verifies SHA-256 hash, and initiates safe in-place upgrades.
    /// </summary>
    public static class UpdateManager
    {
        private static readonly HttpClient _httpClient = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };

        public static async Task CheckForUpdatesAsync(Form owner = null, bool silentIfUpToDate = true)
        {
            try
            {
                string baseUrl = ConfigurationManager.AppSettings["DevelopmentApiURL"] ?? "http://144.91.80.197:57712/api/";
                string manifestUrl = baseUrl.TrimEnd('/') + "/../manifest.json";

                var response = await _httpClient.GetAsync(manifestUrl);
                if (!response.IsSuccessStatusCode)
                    return;

                string jsonContent = await response.Content.ReadAsStringAsync();
                var manifest = JObject.Parse(jsonContent);
                var desktopManifest = manifest["desktop"];

                if (desktopManifest == null)
                    return;

                string latestVersionStr = desktopManifest["latestVersion"]?.ToString();
                string minVersionStr = desktopManifest["minimumVersion"]?.ToString();
                string downloadUrl = desktopManifest["downloadUrl"]?.ToString();
                string expectedSha256 = desktopManifest["sha256"]?.ToString();
                string releaseNotes = desktopManifest["releaseNotes"]?.ToString() ?? "";

                Version currentVersion = Assembly.GetExecutingAssembly().GetName().Version;
                if (!Version.TryParse(latestVersionStr, out Version latestVersion))
                    return;

                Version minVersion = Version.TryParse(minVersionStr, out Version min) ? min : new Version(1, 0, 0);

                if (currentVersion < latestVersion)
                {
                    bool isMandatory = currentVersion < minVersion;
                    string promptMessage = $"A new version of PNGEC Provincial Application is available!\n\n" +
                                           $"Current Version: {currentVersion}\n" +
                                           $"Latest Version:  {latestVersion}\n\n" +
                                           $"Release Notes:\n{releaseNotes}\n\n" +
                                           (isMandatory ? "This update is required to continue." : "Would you like to download and install this update now?");

                    MessageBoxButtons buttons = isMandatory ? MessageBoxButtons.OK : MessageBoxButtons.YesNo;
                    MessageBoxIcon icon = isMandatory ? MessageBoxIcon.Warning : MessageBoxIcon.Information;

                    DialogResult result = MessageBox.Show(owner, promptMessage, "PNGEC Auto-Update", buttons, icon);

                    if (result == DialogResult.Yes || (isMandatory && result == DialogResult.OK))
                    {
                        await DownloadAndApplyUpdateAsync(downloadUrl, expectedSha256);
                    }
                }
                else if (!silentIfUpToDate)
                {
                    MessageBox.Show(owner, $"You are running the latest version ({currentVersion}).", "PNGEC Up to Date", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
            }
            catch
            {
                // Non-blocking: Fail silently on network errors during background check
            }
        }

        private static async Task DownloadAndApplyUpdateAsync(string downloadUrl, string expectedSha256)
        {
            try
            {
                string tempDir = Path.Combine(Path.GetTempPath(), "PNGEC_Update");
                Directory.CreateDirectory(tempDir);
                string tempZip = Path.Combine(tempDir, "update.zip");

                byte[] packageBytes = await _httpClient.GetByteArrayAsync(downloadUrl);

                if (!string.IsNullOrWhiteSpace(expectedSha256))
                {
                    using (var sha = SHA256.Create())
                    {
                        byte[] hashBytes = sha.ComputeHash(packageBytes);
                        string computedHash = BitConverter.ToString(hashBytes).Replace("-", "").ToLowerInvariant();

                        if (!string.Equals(computedHash, expectedSha256.Trim(), StringComparison.OrdinalIgnoreCase))
                        {
                            MessageBox.Show("Downloaded update package failed integrity verification (SHA-256 mismatch). Installation aborted.", "Security Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
                            return;
                        }
                    }
                }

                File.WriteAllBytes(tempZip, packageBytes);

                string updaterExe = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "PNGEC.Updater.exe");
                if (File.Exists(updaterExe))
                {
                    Process.Start(updaterExe, $"\"{tempZip}\" \"{AppDomain.CurrentDomain.BaseDirectory}\" {Process.GetCurrentProcess().Id}");
                    Environment.Exit(0);
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Failed to download update: {ex.Message}", "Update Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }
    }
}
