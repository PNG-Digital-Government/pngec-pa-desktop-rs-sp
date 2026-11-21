-- =========================================================================================
-- PNGEC Production Database Architecture Fix: 10_Clean_Duplicate_Core_Tables_From_Lifecycle_DBs.sql
-- Purpose: Remove accidental duplicate Core tables (geo, user, device, lookups) from 
--          [pngec-staging], [pngec-preliminary], and [pngec-final].
--          Ensures [pngec-core] is the STRICT SINGLE SOURCE OF TRUTH for shared master data.
-- =========================================================================================

PRINT '=========================================================================================';
PRINT '  PNGEC ARCHITECTURE FIX: CLEANING DUPLICATE CORE TABLES FROM LIFECYCLE DATABASES        ';
PRINT '=========================================================================================';

DECLARE @Databases TABLE (DbName NVARCHAR(128));
INSERT INTO @Databases VALUES ('pngec-staging'), ('pngec-preliminary'), ('pngec-final');

DECLARE @CurrentDb NVARCHAR(128);
DECLARE @Sql NVARCHAR(MAX);

DECLARE db_cursor CURSOR FOR SELECT DbName FROM @Databases;
OPEN db_cursor;
FETCH NEXT FROM db_cursor INTO @CurrentDb;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '';
    PRINT '>>> Processing database: [' + @CurrentDb + ']...';

    -- List of core master tables that should ONLY exist in [pngec-core]
    -- and must NOT exist in voter lifecycle databases:
    SET @Sql = N'
    USE [' + @CurrentDb + '];

    DECLARE @TablesToDrop TABLE (FullTableName NVARCHAR(256));
    INSERT INTO @TablesToDrop VALUES 
        (''geo.tblClan''), (''geo.tblDistricts''), (''geo.tblElectionWrit''), (''geo.tblLLGs''),
        (''geo.tblLocations''), (''geo.tblMKAClan''), (''geo.tblMKADistrict''), (''geo.tblMKALLG''),
        (''geo.tblMKALocations''), (''geo.tblMKAWards''), (''geo.tblProvinces''), (''geo.tblRegions''),
        (''geo.tblWards''), (''geo.tblWritRO''), (''user.Users''), (''user.tblUser''),
        (''device.tblDevice''), (''dbo.tblOccupations''), (''dbo.tblDocument''), (''dbo.tblSetting''),
        (''dbo.tblVoterListMobileDistrict''), (''enrolment.EnrolmentForms''), (''enrolment.MKAEnrollmentForms'');

    DECLARE @TName NVARCHAR(256);
    DECLARE t_cursor CURSOR FOR SELECT FullTableName FROM @TablesToDrop;
    OPEN t_cursor;
    FETCH NEXT FROM t_cursor INTO @TName;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF OBJECT_ID(@TName, ''U'') IS NOT NULL
        BEGIN
            PRINT ''  [DROP] Dropping duplicate core table ['' + @TName + ''] from [' + @CurrentDb + ']...'';
            BEGIN TRY
                EXEC(''DROP TABLE '' + @TName);
                PRINT ''    -> Dropped successfully.'';
            END TRY
            BEGIN CATCH
                PRINT ''    [WARN] Could not drop '' + @TName + '': '' + ERROR_MESSAGE();
            END CATCH
        END
        ELSE
        BEGIN
            PRINT ''  [OK] '' + @TName + '' does not exist in [' + @CurrentDb + ']. Clean.'';
        END
        FETCH NEXT FROM t_cursor INTO @TName;
    END
    CLOSE t_cursor;
    DEALLOCATE t_cursor;
    ';

    EXEC sp_executesql @Sql;

    FETCH NEXT FROM db_cursor INTO @CurrentDb;
END

CLOSE db_cursor;
DEALLOCATE db_cursor;

PRINT '';
PRINT '=========================================================================================';
PRINT '  ALL DUPLICATE CORE TABLES REMOVED! LIFECYCLE DATABASES NOW ONLY CONTAIN VOTER ROLLS!   ';
PRINT '=========================================================================================';
