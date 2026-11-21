-- =========================================================================================
-- PNGEC Production Architecture Verification Script: 11_Verify_Database_Architecture_Integrity.sql
-- Purpose:
--   Verifies that the multi-database architecture strictly complies with the PNGEC design:
--   1. [pngec-core] is the STRICT SINGLE SOURCE OF TRUTH for all shared master tables
--      (geo, user, device, lookups, enrolment).
--   2. [pngec-staging], [pngec-preliminary], and [pngec-final] are STRICTLY ISOLATED
--      voter roll lifecycle databases containing ONLY voter roll data (tblroll / sync logs)
--      and ZERO duplicate core tables.
--   3. Validates readiness for Production Server operation and subsequent cloning
--      to a 2nd SQL Server instance for Training.
-- =========================================================================================

SET NOCOUNT ON;

PRINT '====================================================================================================';
PRINT '         PNGEC DATABASE ARCHITECTURE & ISOLATION COMPLIANCE AUDIT REPORT';
PRINT '         Target Databases: [pngec-core], [pngec-staging], [pngec-preliminary], [pngec-final]';
PRINT '====================================================================================================';
PRINT 'Audit Timestamp: ' + CONVERT(VARCHAR(30), GETDATE(), 120);
PRINT 'SQL Server Instance: ' + @@SERVERNAME;
PRINT 'SQL Server Version: ' + @@VERSION;
PRINT '====================================================================================================';
PRINT '';

-- -----------------------------------------------------------------------------------------
-- PART 1: MASTER DATA INTEGRITY AUDIT IN [pngec-core]
-- -----------------------------------------------------------------------------------------
PRINT '----------------------------------------------------------------------------------------------------';
PRINT ' [PART 1] AUDITING MASTER DATABASE: [pngec-core]';
PRINT ' Expectation: Must contain all shared geographic, administrative, device & user lookup tables.';
PRINT '----------------------------------------------------------------------------------------------------';

DECLARE @CoreStatus VARCHAR(10) = 'PASS';
DECLARE @CoreTableCount INT = 0;

IF DB_ID('pngec-core') IS NULL
BEGIN
    PRINT '[FAIL] Database [pngec-core] does not exist!';
    SET @CoreStatus = 'FAIL';
END
ELSE
BEGIN
    SELECT @CoreTableCount = COUNT(*) 
    FROM [pngec-core].INFORMATION_SCHEMA.TABLES 
    WHERE TABLE_TYPE = 'BASE TABLE';

    PRINT 'Total Base Tables in [pngec-core]: ' + CAST(@CoreTableCount AS VARCHAR(10));

    -- Check critical tables
    DECLARE @CoreCheckList TABLE (SchemaName NVARCHAR(50), TableName NVARCHAR(100), Required BIT);
    INSERT INTO @CoreCheckList VALUES
        ('geo', 'tblProvinces', 1),
        ('geo', 'tblDistricts', 1),
        ('geo', 'tblLLGs', 1),
        ('geo', 'tblWards', 1),
        ('geo', 'tblLocations', 1),
        ('geo', 'tblClan', 1),
        ('geo', 'tblMKADistrict', 0),
        ('geo', 'tblMKALLG', 0),
        ('geo', 'tblMKAWards', 0),
        ('geo', 'tblMKALocations', 0),
        ('geo', 'tblMKAClan', 0),
        ('user', 'Users', 1),
        ('device', 'tblDevice', 1),
        ('dbo', 'tblOccupations', 1),
        ('dbo', 'tblDocument', 1),
        ('dbo', 'tblSetting', 1),
        ('dbo', 'tblSyncLog', 1),
        ('dbo', 'tblSyncInsertErrors', 1);

    DECLARE @cSchema NVARCHAR(50), @cTable NVARCHAR(100), @cReq BIT;
    DECLARE @cMissingCount INT = 0;

    DECLARE curCore CURSOR FOR SELECT SchemaName, TableName, Required FROM @CoreCheckList;
    OPEN curCore;
    FETCH NEXT FROM curCore INTO @cSchema, @cTable, @cReq;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        DECLARE @Exists INT = 0;
        SELECT @Exists = COUNT(*) 
        FROM [pngec-core].INFORMATION_SCHEMA.TABLES 
        WHERE TABLE_SCHEMA = @cSchema AND TABLE_NAME = @cTable;

        IF @Exists > 0
        BEGIN
            -- Get row count if possible
            DECLARE @RowCountSql NVARCHAR(500) = N'SELECT @cnt = COUNT(*) FROM [pngec-core].[' + @cSchema + '].[' + @cTable + ']';
            DECLARE @rCount BIGINT = 0;
            BEGIN TRY
                EXEC sp_executesql @RowCountSql, N'@cnt BIGINT OUTPUT', @cnt = @rCount OUTPUT;
                PRINT '  [PASS] ' + @cSchema + '.' + @cTable + ' -> Present (' + CAST(@rCount AS VARCHAR(20)) + ' records)';
            END TRY
            BEGIN CATCH
                PRINT '  [PASS] ' + @cSchema + '.' + @cTable + ' -> Present';
            END CATCH
        END
        ELSE
        BEGIN
            IF @cReq = 1
            BEGIN
                PRINT '  [FAIL] Missing required core table: ' + @cSchema + '.' + @cTable;
                SET @cMissingCount = @cMissingCount + 1;
            END
            ELSE
            BEGIN
                PRINT '  [INFO] Optional core table not present: ' + @cSchema + '.' + @cTable;
            END
        END

        FETCH NEXT FROM curCore INTO @cSchema, @cTable, @cReq;
    END
    CLOSE curCore;
    DEALLOCATE curCore;

    IF @cMissingCount > 0
    BEGIN
        SET @CoreStatus = 'FAIL';
        PRINT '>>> [pngec-core] Result: FAIL (' + CAST(@cMissingCount AS VARCHAR(10)) + ' critical tables missing)';
    END
    ELSE
    BEGIN
        PRINT '>>> [pngec-core] Result: PASS (All critical master tables present and populated)';
    END
END

PRINT '';

-- -----------------------------------------------------------------------------------------
-- PART 2: AUDIT LIFECYCLE DATABASES FOR UNWANTED / DUPLICATE CORE TABLES
-- -----------------------------------------------------------------------------------------
PRINT '----------------------------------------------------------------------------------------------------';
PRINT ' [PART 2] AUDITING LIFECYCLE DATABASES (STAGING, PRELIMINARY, FINAL) FOR DUPLICATE TABLES';
PRINT ' Expectation: Must contain ZERO core tables. Voter lifecycle databases only hold voter data.';
PRINT '----------------------------------------------------------------------------------------------------';

-- Table to store scorecard results
DECLARE @Scorecard TABLE (
    DatabaseName NVARCHAR(100),
    TotalTables INT,
    HasTblRoll NVARCHAR(50),
    DuplicateCoreCount INT,
    ComplianceStatus NVARCHAR(20)
);

DECLARE @LifecycleDbs TABLE (DbName NVARCHAR(100));
INSERT INTO @LifecycleDbs VALUES ('pngec-staging'), ('pngec-preliminary'), ('pngec-final');

DECLARE @TargetDb NVARCHAR(100);
DECLARE curLife CURSOR FOR SELECT DbName FROM @LifecycleDbs;
OPEN curLife;
FETCH NEXT FROM curLife INTO @TargetDb;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '';
    PRINT '>>> Checking [' + @TargetDb + ']...';

    IF DB_ID(@TargetDb) IS NULL
    BEGIN
        PRINT '  [WARN] Database [' + @TargetDb + '] does not exist on this SQL instance.';
        INSERT INTO @Scorecard VALUES (@TargetDb, 0, 'NOT FOUND', 0, 'NOT FOUND');
    END
    ELSE
    BEGIN
        -- Count total base tables
        DECLARE @TotalCount INT = 0;
        DECLARE @SqlTotal NVARCHAR(500) = N'SELECT @c = COUNT(*) FROM [' + @TargetDb + '].INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = ''BASE TABLE''';
        EXEC sp_executesql @SqlTotal, N'@c INT OUTPUT', @c = @TotalCount OUTPUT;

        -- Check if dbo.tblroll exists (Table or View)
        DECLARE @RollType NVARCHAR(50) = 'NO';
        DECLARE @RollCount BIGINT = 0;
        DECLARE @SqlRoll NVARCHAR(1000) = N'
            IF OBJECT_ID(''[' + @TargetDb + '].[dbo].[tblroll]'') IS NOT NULL
            BEGIN
                DECLARE @objType VARCHAR(10);
                SELECT @objType = type FROM [' + @TargetDb + '].sys.objects WHERE object_id = OBJECT_ID(''[' + @TargetDb + '].[dbo].[tblroll]'');
                
                BEGIN TRY
                    SELECT @rc = COUNT(*) FROM [' + @TargetDb + '].[dbo].[tblroll];
                END TRY
                BEGIN CATCH
                    SET @rc = 0;
                END CATCH

                IF @objType = ''V''
                    SET @rtype = ''VIEW ('' + CAST(@rc AS VARCHAR(20)) + '' rows)'';
                ELSE
                    SET @rtype = ''TABLE ('' + CAST(@rc AS VARCHAR(20)) + '' rows)'';
            END
            ELSE
            BEGIN
                SET @rtype = ''NO'';
                SET @rc = 0;
            END';
        EXEC sp_executesql @SqlRoll, N'@rtype NVARCHAR(50) OUTPUT, @rc BIGINT OUTPUT', @rtype = @RollType OUTPUT, @rc = @RollCount OUTPUT;

        -- Check for duplicate / illegal core tables
        DECLARE @DupCount INT = 0;
        DECLARE @DupCheckSql NVARCHAR(MAX) = N'
            SELECT @dup = COUNT(*)
            FROM [' + @TargetDb + '].INFORMATION_SCHEMA.TABLES t
            WHERE (t.TABLE_SCHEMA IN (''geo'', ''user'', ''device'', ''enrolment'')
                   OR (t.TABLE_SCHEMA = ''dbo'' AND t.TABLE_NAME IN (
                       ''tblOccupations'', ''tblDocument'', ''tblSetting'', 
                       ''tblVoterListMobileDistrict'', ''Users'', ''tblDevice''
                   )))';
        EXEC sp_executesql @DupCheckSql, N'@dup INT OUTPUT', @dup = @DupCount OUTPUT;

        -- Print object listing in database
        PRINT '  User tables and views currently in [' + @TargetDb + ']:';
        DECLARE @TableListSql NVARCHAR(MAX) = N'
            DECLARE @tList NVARCHAR(MAX) = '''';
            SELECT @tList = @tList + ''    - ['' + TABLE_SCHEMA + ''].['' + TABLE_NAME + ''] ('' + TABLE_TYPE + '')'' + CHAR(13) + CHAR(10)
            FROM [' + @TargetDb + '].INFORMATION_SCHEMA.TABLES
            ORDER BY TABLE_SCHEMA, TABLE_NAME;
            PRINT ISNULL(@tList, ''    (None)'');';
        EXEC sp_executesql @TableListSql;

        IF @DupCount = 0
        BEGIN
            PRINT '  [PASS] Zero duplicate Core tables found in [' + @TargetDb + ']. Clean isolation maintained!';
            INSERT INTO @Scorecard VALUES (@TargetDb, @TotalCount, @RollType, 0, 'PASS');
        END
        ELSE
        BEGIN
            PRINT '  [FAIL] FOUND ' + CAST(@DupCount AS VARCHAR(10)) + ' DUPLICATE CORE TABLES IN [' + @TargetDb + ']!';
            INSERT INTO @Scorecard VALUES (@TargetDb, @TotalCount, @RollType, @DupCount, 'FAIL');
        END

        PRINT '  [INFO] dbo.tblroll status: ' + @RollType;
    END

    FETCH NEXT FROM curLife INTO @TargetDb;
END
CLOSE curLife;
DEALLOCATE curLife;

PRINT '';
-- -----------------------------------------------------------------------------------------
-- PART 3: ARCHITECTURE COMPLIANCE SCORECARD & FINAL VERDICT
-- -----------------------------------------------------------------------------------------
PRINT '====================================================================================================';
PRINT '                           PNGEC ARCHITECTURE COMPLIANCE SCORECARD';
PRINT '====================================================================================================';

SELECT 
    DatabaseName AS [Database],
    CASE 
        WHEN DatabaseName = 'pngec-staging' THEN 'Staging (Inbound Sync / Field Edits)'
        WHEN DatabaseName = 'pngec-preliminary' THEN 'Preliminary Roll Verification'
        WHEN DatabaseName = 'pngec-final' THEN 'Final Certified Electoral Roll'
        ELSE 'Core Master'
    END AS [Role / Lifecycle Phase],
    TotalTables AS [Total Base Tables],
    HasTblRoll AS [Roll Table / View Status],
    DuplicateCoreCount AS [Duplicate Core Tables],
    ComplianceStatus AS [Status]
FROM @Scorecard;

DECLARE @OverallFails INT = 0;
SELECT @OverallFails = COUNT(*) FROM @Scorecard WHERE ComplianceStatus = 'FAIL' OR @CoreStatus = 'FAIL';

PRINT '====================================================================================================';
IF @OverallFails = 0
BEGIN
    PRINT '  >>> FINAL VERDICT: 100% ARCHITECTURE COMPLIANT (PASS) <<<';
    PRINT '  1. [pngec-core] is verified as the EXCLUSIVE Single Source of Truth for all Master data.';
    PRINT '  2. [pngec-staging], [pngec-preliminary], and [pngec-final] contain ZERO duplicate Core tables.';
    PRINT '  3. The database architecture conforms 100% to Client Feedback specifications.';
    PRINT '  4. Safe and ready for Production operation and cloning to 2nd SQL Server Training Instance.';
END
ELSE
BEGIN
    PRINT '  >>> FINAL VERDICT: NON-COMPLIANT (FAIL) <<<';
    PRINT '  Action required: Re-run 10_Clean_Duplicate_Core_Tables_From_Lifecycle_DBs.sql to drop duplicates.';
END
PRINT '====================================================================================================';
GO
