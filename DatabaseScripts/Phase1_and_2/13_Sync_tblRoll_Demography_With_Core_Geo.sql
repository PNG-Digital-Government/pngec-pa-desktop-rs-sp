-- =========================================================================================
-- PNGEC Phase 1 & 2: 13_Sync_tblRoll_Demography_With_Core_Geo.sql
-- Purpose: Fix Feedback 4 - Synchronize WardId, LLGId, DistrictId, ProvinceId, RegionId on
--          dbo.tblRoll across pngec-staging, pngec-preliminary, and pngec-final to match
--          the authoritative core geo hierarchy in [pngec-core].[geo].
-- Safety:
--   1. Supports @DryRun = 1 (preview mismatch counts without modifying any data).
--   2. Logs every modified row's old/new geo IDs into [pngec-core].[dbo].[tblRoll_DemographyFix_Backup]
--      for instant 100% rollback if ever needed.
--   3. Executes updates in batches of 10,000 rows to prevent table locks and log bloat on 5M+ rows.
-- =========================================================================================

SET NOCOUNT ON;
GO

USE [pngec-core];
GO

IF OBJECT_ID('dbo.tblRoll_DemographyFix_Backup', 'U') IS NULL
BEGIN
    CREATE TABLE [dbo].[tblRoll_DemographyFix_Backup] (
        [BackupId]       BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        [DbName]         SYSNAME NOT NULL,
        [ElectorId]      BIGINT NULL,
        [LocationId]     INT NULL,
        [OldWardId]      INT NULL,
        [NewWardId]      INT NULL,
        [OldLLGId]       INT NULL,
        [NewLLGId]       INT NULL,
        [OldDistrictId]  INT NULL,
        [NewDistrictId]  INT NULL,
        [OldProvinceId]  INT NULL,
        [NewProvinceId]  INT NULL,
        [OldRegionId]    INT NULL,
        [NewRegionId]    INT NULL,
        [FixedAtUtc]     DATETIME NOT NULL DEFAULT GETUTCDATE()
    );
    PRINT 'Created backup audit table [pngec-core].[dbo].[tblRoll_DemographyFix_Backup].';
END
GO

-- Set @DryRun = 1 to preview counts only without changing data; set @DryRun = 0 to apply fix.
DECLARE @DryRun BIT = 0;
DECLARE @DbName SYSNAME;
DECLARE @SqlCount NVARCHAR(MAX);
DECLARE @SqlStep1 NVARCHAR(MAX);
DECLARE @SqlStep2 NVARCHAR(MAX);

DECLARE db_cursor CURSOR FOR
SELECT name
FROM sys.databases
WHERE name IN ('pngec-staging', 'pngec-preliminary', 'pngec-final');

OPEN db_cursor;
FETCH NEXT FROM db_cursor INTO @DbName;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '---------------------------------------------------------------------------------';
    PRINT 'Checking [' + @DbName + ']...';

    SET @SqlCount = CAST(N'' AS NVARCHAR(MAX)) + N'
    USE [' + @DbName + N'];
    IF OBJECT_ID(''dbo.tblRoll'', ''U'') IS NOT NULL
    BEGIN
        DECLARE @MismatchLoc INT = 0;
        DECLARE @MismatchWard INT = 0;

        SELECT @MismatchLoc = COUNT(1)
        FROM dbo.tblRoll AS R WITH (NOLOCK)
        INNER JOIN [pngec-core].[geo].[tblLocations] AS L  WITH (NOLOCK) ON L.LocationId  = R.LocationId
        INNER JOIN [pngec-core].[geo].[tblWards]     AS W  WITH (NOLOCK) ON W.WardId      = L.WardId
        INNER JOIN [pngec-core].[geo].[tblLLGs]      AS LL WITH (NOLOCK) ON LL.LLGId      = W.LLGId
        INNER JOIN [pngec-core].[geo].[tblDistricts] AS D  WITH (NOLOCK) ON D.DistrictId  = LL.DistrictId
        INNER JOIN [pngec-core].[geo].[tblProvinces] AS P  WITH (NOLOCK) ON P.ProvinceId  = D.ProvinceId
        WHERE ISNULL(R.LocationId, 0) > 0
          AND (
              ISNULL(R.WardId, 0)     <> W.WardId OR
              ISNULL(R.LLGId, 0)      <> LL.LLGId OR
              ISNULL(R.DistrictId, 0) <> D.DistrictId OR
              ISNULL(R.ProvinceId, 0) <> P.ProvinceId OR
              ISNULL(R.RegionId, 0)   <> P.RegionId
          );

        SELECT @MismatchWard = COUNT(1)
        FROM dbo.tblRoll AS R WITH (NOLOCK)
        INNER JOIN [pngec-core].[geo].[tblWards]     AS W  WITH (NOLOCK) ON W.WardId      = R.WardId
        INNER JOIN [pngec-core].[geo].[tblLLGs]      AS LL WITH (NOLOCK) ON LL.LLGId      = W.LLGId
        INNER JOIN [pngec-core].[geo].[tblDistricts] AS D  WITH (NOLOCK) ON D.DistrictId  = LL.DistrictId
        INNER JOIN [pngec-core].[geo].[tblProvinces] AS P  WITH (NOLOCK) ON P.ProvinceId  = D.ProvinceId
        WHERE ISNULL(R.LocationId, 0) = 0
          AND ISNULL(R.WardId, 0) > 0
          AND (
              ISNULL(R.LLGId, 0)      <> LL.LLGId OR
              ISNULL(R.DistrictId, 0) <> D.DistrictId OR
              ISNULL(R.ProvinceId, 0) <> P.ProvinceId OR
              ISNULL(R.RegionId, 0)   <> P.RegionId
          );

        PRINT ''  [' + @DbName + N'] Mismatches by LocationId: '' + CAST(@MismatchLoc AS VARCHAR(20)) + '', by WardId: '' + CAST(@MismatchWard AS VARCHAR(20));
    END';

    EXEC sp_executesql @SqlCount;

    IF (@DryRun = 0)
    BEGIN
        SET @SqlStep1 = CAST(N'' AS NVARCHAR(MAX)) + N'
        USE [' + @DbName + N'];
        IF OBJECT_ID(''dbo.tblRoll'', ''U'') IS NOT NULL
        BEGIN
            DECLARE @BatchCount INT = 1;
            DECLARE @TotalLocUpdated INT = 0;

            WHILE (@BatchCount > 0)
            BEGIN
                UPDATE TOP (10000) R
                SET
                    R.WardId     = W.WardId,
                    R.LLGId      = LL.LLGId,
                    R.DistrictId = D.DistrictId,
                    R.ProvinceId = P.ProvinceId,
                    R.RegionId   = P.RegionId
                OUTPUT
                    ''' + @DbName + N''',
                    inserted.ElectorId,
                    inserted.LocationId,
                    deleted.WardId,     inserted.WardId,
                    deleted.LLGId,      inserted.LLGId,
                    deleted.DistrictId, inserted.DistrictId,
                    deleted.ProvinceId, inserted.ProvinceId,
                    deleted.RegionId,   inserted.RegionId
                INTO [pngec-core].[dbo].[tblRoll_DemographyFix_Backup]
                    (DbName, ElectorId, LocationId, OldWardId, NewWardId, OldLLGId, NewLLGId, OldDistrictId, NewDistrictId, OldProvinceId, NewProvinceId, OldRegionId, NewRegionId)
                FROM dbo.tblRoll AS R
                INNER JOIN [pngec-core].[geo].[tblLocations] AS L  ON L.LocationId  = R.LocationId
                INNER JOIN [pngec-core].[geo].[tblWards]     AS W  ON W.WardId      = L.WardId
                INNER JOIN [pngec-core].[geo].[tblLLGs]      AS LL ON LL.LLGId      = W.LLGId
                INNER JOIN [pngec-core].[geo].[tblDistricts] AS D  ON D.DistrictId  = LL.DistrictId
                INNER JOIN [pngec-core].[geo].[tblProvinces] AS P  ON P.ProvinceId  = D.ProvinceId
                WHERE ISNULL(R.LocationId, 0) > 0
                  AND (
                      ISNULL(R.WardId, 0)     <> W.WardId OR
                      ISNULL(R.LLGId, 0)      <> LL.LLGId OR
                      ISNULL(R.DistrictId, 0) <> D.DistrictId OR
                      ISNULL(R.ProvinceId, 0) <> P.ProvinceId OR
                      ISNULL(R.RegionId, 0)   <> P.RegionId
                  );

                SET @BatchCount = @@ROWCOUNT;
                SET @TotalLocUpdated = @TotalLocUpdated + @BatchCount;
            END
            PRINT ''  [' + @DbName + N'] Updated '' + CAST(@TotalLocUpdated AS VARCHAR(20)) + '' rows by LocationId.'';
        END';

        EXEC sp_executesql @SqlStep1;

        SET @SqlStep2 = CAST(N'' AS NVARCHAR(MAX)) + N'
        USE [' + @DbName + N'];
        IF OBJECT_ID(''dbo.tblRoll'', ''U'') IS NOT NULL
        BEGIN
            DECLARE @BatchCount2 INT = 1;
            DECLARE @TotalWardUpdated INT = 0;

            WHILE (@BatchCount2 > 0)
            BEGIN
                UPDATE TOP (10000) R
                SET
                    R.LLGId      = LL.LLGId,
                    R.DistrictId = D.DistrictId,
                    R.ProvinceId = P.ProvinceId,
                    R.RegionId   = P.RegionId
                OUTPUT
                    ''' + @DbName + N''',
                    inserted.ElectorId,
                    inserted.LocationId,
                    deleted.WardId,     inserted.WardId,
                    deleted.LLGId,      inserted.LLGId,
                    deleted.DistrictId, inserted.DistrictId,
                    deleted.ProvinceId, inserted.ProvinceId,
                    deleted.RegionId,   inserted.RegionId
                INTO [pngec-core].[dbo].[tblRoll_DemographyFix_Backup]
                    (DbName, ElectorId, LocationId, OldWardId, NewWardId, OldLLGId, NewLLGId, OldDistrictId, NewDistrictId, OldProvinceId, NewProvinceId, OldRegionId, NewRegionId)
                FROM dbo.tblRoll AS R
                INNER JOIN [pngec-core].[geo].[tblWards]     AS W  ON W.WardId      = R.WardId
                INNER JOIN [pngec-core].[geo].[tblLLGs]      AS LL ON LL.LLGId      = W.LLGId
                INNER JOIN [pngec-core].[geo].[tblDistricts] AS D  ON D.DistrictId  = LL.DistrictId
                INNER JOIN [pngec-core].[geo].[tblProvinces] AS P  ON P.ProvinceId  = D.ProvinceId
                WHERE ISNULL(R.LocationId, 0) = 0
                  AND ISNULL(R.WardId, 0) > 0
                  AND (
                      ISNULL(R.LLGId, 0)      <> LL.LLGId OR
                      ISNULL(R.DistrictId, 0) <> D.DistrictId OR
                      ISNULL(R.ProvinceId, 0) <> P.ProvinceId OR
                      ISNULL(R.RegionId, 0)   <> P.RegionId
                  );

                SET @BatchCount2 = @@ROWCOUNT;
                SET @TotalWardUpdated = @TotalWardUpdated + @BatchCount2;
            END
            PRINT ''  [' + @DbName + N'] Updated '' + CAST(@TotalWardUpdated AS VARCHAR(20)) + '' rows by WardId.'';
        END';

        EXEC sp_executesql @SqlStep2;
    END

    FETCH NEXT FROM db_cursor INTO @DbName;
END

CLOSE db_cursor;
DEALLOCATE db_cursor;
GO

PRINT '=================================================================================';
PRINT '  tblRoll DEMOGRAPHY SYNC WITH CORE GEO COMPLETED                                ';
PRINT '=================================================================================';
GO
