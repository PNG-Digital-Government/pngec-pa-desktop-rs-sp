-- =========================================================================================
-- PNGEC Production Architecture Fix: 10_Clean_Duplicate_Core_Tables_From_Lifecycle_DBs.sql
-- Purpose:
--   Completely removes all accidental duplicate Core tables (geo, user, device, lookups)
--   from [pngec-staging], [pngec-preliminary], and [pngec-final].
--
-- How it works:
--   1. Automatically drops ALL Foreign Key constraints in staging/preliminary/final 
--      so tables can be dropped without constraint violations.
--   2. Dynamically drops ALL tables under schemas [geo], [user], [device], [enrolment].
--   3. Drops any duplicate core/lookup/temporary tables in [dbo].
--   4. Cleans up empty schemas [geo], [user], [device], [enrolment].
--   5. STRICTLY PRESERVES [dbo].[tblroll] (voter rolls) and sync logs/errors.
--   6. Automatically verifies the result and displays the compliance scorecard.
-- =========================================================================================

SET NOCOUNT ON;

PRINT '=========================================================================================';
PRINT '  PNGEC ARCHITECTURE FIX: FORCE-CLEANING DUPLICATE CORE TABLES FROM LIFECYCLE DATABASES  ';
PRINT '=========================================================================================';
PRINT 'Timestamp: ' + CONVERT(VARCHAR(30), GETDATE(), 120);
PRINT '';

DECLARE @Databases TABLE (DbName NVARCHAR(128));
INSERT INTO @Databases VALUES ('pngec-staging'), ('pngec-preliminary'), ('pngec-final');

DECLARE @CurrentDb NVARCHAR(128);
DECLARE @Sql NVARCHAR(MAX);

DECLARE db_cursor CURSOR FOR SELECT DbName FROM @Databases;
OPEN db_cursor;
FETCH NEXT FROM db_cursor INTO @CurrentDb;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '-----------------------------------------------------------------------------------------';
    PRINT '>>> Processing database: [' + @CurrentDb + ']...';
    PRINT '-----------------------------------------------------------------------------------------';

    IF DB_ID(@CurrentDb) IS NULL
    BEGIN
        PRINT '  [WARN] Database [' + @CurrentDb + '] not found on this SQL Server instance.';
    END
    ELSE
    BEGIN
        SET @Sql = N'
        USE [' + @CurrentDb + '];

        -- 1. DROP ALL FOREIGN KEY CONSTRAINTS (Removes blocking dependencies)
        DECLARE @DropFkSql NVARCHAR(MAX) = N'''';
        SELECT @DropFkSql = @DropFkSql + 
            N''ALTER TABLE ['' + s.name + N''].['' + t.name + N''] DROP CONSTRAINT ['' + fk.name + N''];'' + CHAR(13) + CHAR(10)
        FROM sys.foreign_keys fk
        JOIN sys.tables t ON fk.parent_object_id = t.object_id
        JOIN sys.schemas s ON t.schema_id = s.schema_id;

        IF LEN(@DropFkSql) > 0
        BEGIN
            PRINT ''  [1/4] Dropping foreign key constraints...'';
            EXEC sp_executesql @DropFkSql;
            PRINT ''        -> All foreign key constraints dropped.'';
        END
        ELSE
        BEGIN
            PRINT ''  [1/4] No foreign key constraints to drop.'';
        END

        -- 2. DROP ALL TABLES IN CORE SCHEMAS (geo, user, device, enrolment)
        DECLARE @DropCoreTablesSql NVARCHAR(MAX) = N'''';
        SELECT @DropCoreTablesSql = @DropCoreTablesSql + 
            N''DROP TABLE ['' + s.name + N''].['' + t.name + N''];'' + CHAR(13) + CHAR(10)
        FROM sys.tables t
        JOIN sys.schemas s ON t.schema_id = s.schema_id
        WHERE s.name IN (''geo'', ''user'', ''device'', ''enrolment'');

        IF LEN(@DropCoreTablesSql) > 0
        BEGIN
            PRINT ''  [2/4] Dropping tables in schemas [geo], [user], [device], [enrolment]...'';
            EXEC sp_executesql @DropCoreTablesSql;
            PRINT ''        -> Core schema tables dropped successfully.'';
        END
        ELSE
        BEGIN
            PRINT ''  [2/4] No tables found in schemas [geo], [user], [device], [enrolment].'';
        END

        -- 3. DROP DUPLICATE CORE/LOOKUP/TEMP TABLES IN SCHEMA [dbo]
        DECLARE @DropDboTablesSql NVARCHAR(MAX) = N'''';
        SELECT @DropDboTablesSql = @DropDboTablesSql + 
            N''DROP TABLE [dbo].['' + t.name + N''];'' + CHAR(13) + CHAR(10)
        FROM sys.tables t
        JOIN sys.schemas s ON t.schema_id = s.schema_id
        WHERE s.name = ''dbo'' 
          AND t.name IN (
              ''tblOccupations'', ''tblDocument'', ''tblSetting'', 
              ''tblVoterListMobileDistrict'', ''Users'', ''tblDevice'',
              ''CsvStaging'', ''KupianoWardRollData'', ''temp_update_checking_by_hb'', 
              ''trf_out'', ''tblActivityLog'', ''tblSevisPassAudit''
          );

        IF LEN(@DropDboTablesSql) > 0
        BEGIN
            PRINT ''  [3/4] Dropping duplicate core/lookup tables from [dbo]...'';
            EXEC sp_executesql @DropDboTablesSql;
            PRINT ''        -> Duplicate dbo tables dropped successfully.'';
        END
        ELSE
        BEGIN
            PRINT ''  [3/4] No duplicate core/lookup tables in [dbo].'';
        END

        -- 4. DROP EMPTY SCHEMAS (geo, user, device, enrolment)
        DECLARE @DropSchemaSql NVARCHAR(MAX) = N'''';
        SELECT @DropSchemaSql = @DropSchemaSql + 
            N''DROP SCHEMA ['' + s.name + N''];'' + CHAR(13) + CHAR(10)
        FROM sys.schemas s
        WHERE s.name IN (''geo'', ''user'', ''device'', ''enrolment'')
          AND NOT EXISTS (SELECT 1 FROM sys.objects o WHERE o.schema_id = s.schema_id);

        IF LEN(@DropSchemaSql) > 0
        BEGIN
            PRINT ''  [4/4] Cleaning up empty schemas...'';
            EXEC sp_executesql @DropSchemaSql;
            PRINT ''        -> Empty schemas dropped.'';
        END
        ELSE
        BEGIN
            PRINT ''  [4/4] Schemas clean.'';
        END

        -- 5. CONFIRM REMAINING TABLES IN THIS DATABASE
        PRINT ''  Current remaining tables in [' + @CurrentDb + ']:'' ;
        DECLARE @RemList NVARCHAR(MAX) = N'''';
        SELECT @RemList = @RemList + ''    - ['' + TABLE_SCHEMA + ''].['' + TABLE_NAME + ''] ('' + TABLE_TYPE + '')'' + CHAR(13) + CHAR(10)
        FROM INFORMATION_SCHEMA.TABLES
        ORDER BY TABLE_SCHEMA, TABLE_NAME;
        PRINT ISNULL(@RemList, ''    (None)'');
        ';

        EXEC sp_executesql @Sql;
    END

    FETCH NEXT FROM db_cursor INTO @CurrentDb;
END

CLOSE db_cursor;
DEALLOCATE db_cursor;

PRINT '';
PRINT '=========================================================================================';
PRINT '  ALL DUPLICATE CORE TABLES HAVE BEEN DROPPED. RUNNING FINAL INTEGRITY VERIFICATION...   ';
PRINT '=========================================================================================';
PRINT '';

-- Run Verification Scorecard directly
DECLARE @VerifyScorecard TABLE (
    DatabaseName NVARCHAR(100),
    TotalTables INT,
    RollStatus NVARCHAR(50),
    DuplicateCoreCount INT,
    ComplianceStatus NVARCHAR(20)
);

DECLARE curVerify CURSOR FOR SELECT DbName FROM @Databases;
OPEN curVerify;
FETCH NEXT FROM curVerify INTO @CurrentDb;

WHILE @@FETCH_STATUS = 0
BEGIN
    IF DB_ID(@CurrentDb) IS NOT NULL
    BEGIN
        DECLARE @TotCount INT = 0;
        DECLARE @SqlT NVARCHAR(500) = N'SELECT @c = COUNT(*) FROM [' + @CurrentDb + '].INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = ''BASE TABLE''';
        EXEC sp_executesql @SqlT, N'@c INT OUTPUT', @c = @TotCount OUTPUT;

        DECLARE @rType NVARCHAR(50) = 'NO';
        DECLARE @SqlR NVARCHAR(1000) = N'
            IF OBJECT_ID(''[' + @CurrentDb + '].[dbo].[tblroll]'') IS NOT NULL
            BEGIN
                DECLARE @objType VARCHAR(10);
                SELECT @objType = type FROM [' + @CurrentDb + '].sys.objects WHERE object_id = OBJECT_ID(''[' + @CurrentDb + '].[dbo].[tblroll]'');
                DECLARE @rc BIGINT = 0;
                BEGIN TRY SELECT @rc = COUNT(*) FROM [' + @CurrentDb + '].[dbo].[tblroll]; END TRY BEGIN CATCH SET @rc = 0; END CATCH
                IF @objType = ''V''
                    SET @rt = ''VIEW ('' + CAST(@rc AS VARCHAR(20)) + '' rows)'';
                ELSE
                    SET @rt = ''TABLE ('' + CAST(@rc AS VARCHAR(20)) + '' rows)'';
            END
            ELSE
            BEGIN
                SET @rt = ''NO'';
            END';
        EXEC sp_executesql @SqlR, N'@rt NVARCHAR(50) OUTPUT', @rt = @rType OUTPUT;

        DECLARE @dCount INT = 0;
        DECLARE @SqlD NVARCHAR(MAX) = N'
            SELECT @dup = COUNT(*)
            FROM [' + @CurrentDb + '].INFORMATION_SCHEMA.TABLES t
            WHERE (t.TABLE_SCHEMA IN (''geo'', ''user'', ''device'', ''enrolment'')
                   OR (t.TABLE_SCHEMA = ''dbo'' AND t.TABLE_NAME IN (
                       ''tblOccupations'', ''tblDocument'', ''tblSetting'', 
                       ''tblVoterListMobileDistrict'', ''Users'', ''tblDevice'',
                       ''CsvStaging'', ''KupianoWardRollData'', ''temp_update_checking_by_hb'', ''trf_out''
                   )))';
        EXEC sp_executesql @SqlD, N'@dup INT OUTPUT', @dup = @dCount OUTPUT;

        INSERT INTO @VerifyScorecard VALUES (
            @CurrentDb, 
            @TotCount, 
            @rType, 
            @dCount, 
            CASE WHEN @dCount = 0 THEN 'PASS' ELSE 'FAIL' END
        );
    END
    FETCH NEXT FROM curVerify INTO @CurrentDb;
END
CLOSE curVerify;
DEALLOCATE curVerify;

SELECT 
    DatabaseName AS [Database],
    TotalTables AS [Total Base Tables],
    RollStatus AS [Roll Table / View Status],
    DuplicateCoreCount AS [Duplicate Core Tables],
    ComplianceStatus AS [Status]
FROM @VerifyScorecard;

PRINT '=========================================================================================';
IF NOT EXISTS (SELECT 1 FROM @VerifyScorecard WHERE ComplianceStatus = 'FAIL')
BEGIN
    PRINT '  >>> VERIFICATION COMPLETE: ALL LIFECYCLE DATABASES ARE 100% CLEAN AND PASSING! <<<';
END
ELSE
BEGIN
    PRINT '  >>> SOME DATABASES STILL CONTAIN DUPLICATES. PLEASE REVIEW OUTPUT ABOVE. <<<';
END
PRINT '=========================================================================================';
GO
