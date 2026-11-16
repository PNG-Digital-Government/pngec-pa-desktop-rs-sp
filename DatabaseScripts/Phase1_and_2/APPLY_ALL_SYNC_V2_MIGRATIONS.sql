USE [pngec-core];
GO

-- ===================================================================
-- SCRIPT: 01_Create_tblSyncLog_and_Sequences.sql 
-- ===================================================================
-- =========================================================================================
-- PNGEC Phase 1 Migration: 01_Create_tblSyncLog_and_Sequences.sql
-- Purpose: Provides idempotency tracking table, atomic sequence generator, and constraints
-- =========================================================================================

USE [pngec-core];
GO

-- 1. Create tblSyncLog for client-generated UploadId tracking & safe retries
IF NOT EXISTS (SELECT * FROM sys.tables WHERE name = 'tblSyncLog')
BEGIN
    CREATE TABLE [dbo].[tblSyncLog](
        [SyncLogId] BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        [UploadId] NVARCHAR(100) NOT NULL,
        [ElectorId] BIGINT NULL,
        [RecordNo] BIGINT NULL,
        [ActionType] NVARCHAR(50) NULL,           -- NEW, UPDATE, TRANSFER_IN, STATUS_CHANGE
        [UserId] INT NULL,
        [DeviceId] NVARCHAR(100) NULL,
        [Status] NVARCHAR(50) NOT NULL,           -- SUCCESS, FAILED, PENDING_QUEUE
        [ErrorMessage] NVARCHAR(MAX) NULL,
        [CreatedDate] DATETIME NOT NULL DEFAULT GETUTCDATE()
    );

    CREATE UNIQUE INDEX [IX_tblSyncLog_UploadId] ON [dbo].[tblSyncLog]([UploadId]);
    CREATE INDEX [IX_tblSyncLog_ElectorId] ON [dbo].[tblSyncLog]([ElectorId]);
    CREATE INDEX [IX_tblSyncLog_CreatedDate] ON [dbo].[tblSyncLog]([CreatedDate]);
    PRINT 'tblSyncLog created successfully with unique index on UploadId.';
END
ELSE
BEGIN
    PRINT 'tblSyncLog already exists.';
END
GO

-- 2. Ensure Synonym for [pngec-staging].[dbo].[tblroll] in [pngec-core]
IF OBJECT_ID('dbo.tblroll', 'U') IS NULL AND OBJECT_ID('dbo.tblroll', 'SN') IS NULL
BEGIN
    CREATE SYNONYM [dbo].[tblroll] FOR [pngec-staging].[dbo].[tblroll];
    PRINT 'Synonym dbo.tblroll created for [pngec-staging].[dbo].[tblroll].';
END
GO

-- 3. Create Sequence for atomic duplicate-proof Voter Numbers
IF NOT EXISTS (SELECT * FROM sys.sequences WHERE name = 'Seq_VoterNumber')
BEGIN
    DECLARE @MaxExistingNo BIGINT = 0;
    
    -- Pick up highest existing RecordNo from staging or start at safe offset
    BEGIN TRY
        SELECT @MaxExistingNo = ISNULL(MAX(RecordNo), 0) FROM [pngec-staging].[dbo].[tblroll];
    END TRY
    BEGIN CATCH
        SET @MaxExistingNo = 0;
    END CATCH
    
    IF @MaxExistingNo < 10000000
        SET @MaxExistingNo = 10000000;

    DECLARE @Sql NVARCHAR(MAX) = 'CREATE SEQUENCE [dbo].[Seq_VoterNumber] START WITH ' + CAST((@MaxExistingNo + 1) AS NVARCHAR(20)) + ' INCREMENT BY 1 NO CYCLE;';
    EXEC sp_executesql @Sql;
    PRINT 'Seq_VoterNumber sequence created starting at ' + CAST((@MaxExistingNo + 1) AS NVARCHAR(20));
END
ELSE
BEGIN
    PRINT 'Seq_VoterNumber sequence already exists.';
END
GO

-- 4. Add Unique Constraint on Voter Number in staging if not already present
IF NOT EXISTS (SELECT * FROM [pngec-staging].sys.indexes WHERE name = 'UQ_tblroll_RecordNo' AND object_id = OBJECT_ID('[pngec-staging].dbo.tblroll'))
BEGIN
    BEGIN TRY
        ALTER TABLE [pngec-staging].[dbo].[tblroll] ADD CONSTRAINT [UQ_tblroll_RecordNo] UNIQUE ([RecordNo]);
        PRINT 'Unique constraint UQ_tblroll_RecordNo added to staging tblroll.';
    END TRY
    BEGIN CATCH
        PRINT 'Could not add unique constraint UQ_tblroll_RecordNo (may have existing duplicates or non-unique records).';
    END CATCH
END
GO



GO

-- ===================================================================
-- SCRIPT: 02_Create_ServiceBroker_Queue_and_Activation.sql 
-- ===================================================================
-- =========================================================================================
-- PNGEC Phase 1 Migration: 02_Create_ServiceBroker_Queue_and_Activation.sql
-- Purpose: Service Broker Queue, Service, Activation Procedure (MAX_QUEUE_READERS = 1)
-- =========================================================================================

USE [pngec-core];
GO

-- 1. Ensure Service Broker and Trustworthy are enabled on the database
IF (SELECT is_broker_enabled FROM sys.databases WHERE name = 'pngec-core') = 0
BEGIN
    ALTER DATABASE [pngec-core] SET ENABLE_BROKER WITH ROLLBACK IMMEDIATE;
    PRINT 'Service Broker enabled on pngec-core.';
END
GO

ALTER DATABASE [pngec-core] SET TRUSTWORTHY ON;
GO

-- 2. Error / Poison message storage table
IF NOT EXISTS (SELECT * FROM sys.tables WHERE name = 'tblSyncInsertErrors')
BEGIN
    CREATE TABLE [dbo].[tblSyncInsertErrors](
        [ErrorId] BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        [ConversationHandle] UNIQUEIDENTIFIER NULL,
        [MessageTypeName] sysname NULL,
        [MessageBody] NVARCHAR(MAX) NULL,
        [ErrorMessage] NVARCHAR(MAX) NULL,
        [ErrorNumber] INT NULL,
        [CreatedDate] DATETIME NOT NULL DEFAULT GETUTCDATE()
    );
    PRINT 'tblSyncInsertErrors created.';
END
GO

-- 3. Message Type for Sync Inserts
IF NOT EXISTS (SELECT * FROM sys.service_message_types WHERE name = '//PNGEC/Sync/InsertMessage')
BEGIN
    CREATE MESSAGE TYPE [//PNGEC/Sync/InsertMessage]
    VALIDATION = WELL_FORMED_XML;
    PRINT 'Message type //PNGEC/Sync/InsertMessage created.';
END
GO

-- 4. Contract
IF NOT EXISTS (SELECT * FROM sys.service_contracts WHERE name = '//PNGEC/Sync/InsertContract')
BEGIN
    CREATE CONTRACT [//PNGEC/Sync/InsertContract]
    (
        [//PNGEC/Sync/InsertMessage] SENT BY INITIATOR
    );
    PRINT 'Contract //PNGEC/Sync/InsertContract created.';
END
GO

-- 5. Activation Stored Procedure for Serialized 1-at-a-time Processing
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF OBJECT_ID('dbo.sp_ProcessSyncInsert', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_ProcessSyncInsert;
GO

CREATE PROCEDURE dbo.sp_ProcessSyncInsert
AS
BEGIN
    SET NOCOUNT ON;
    SET QUOTED_IDENTIFIER ON;
    SET ANSI_NULLS ON;

    DECLARE @ConversationHandle UNIQUEIDENTIFIER;
    DECLARE @MessageTypeName sysname;
    DECLARE @MessageBody XML;

    WHILE (1 = 1)
    BEGIN
        BEGIN TRANSACTION;

        WAITFOR
        (
            RECEIVE TOP(1)
                @ConversationHandle = conversation_handle,
                @MessageTypeName = message_type_name,
                @MessageBody = CAST(message_body AS XML)
            FROM [dbo].[SyncInsertQueue]
        ), TIMEOUT 3000;

        -- If queue is empty, exit loop
        IF (@@ROWCOUNT = 0)
        BEGIN
            ROLLBACK TRANSACTION;
            BREAK;
        END

        IF (@MessageTypeName = '//PNGEC/Sync/InsertMessage')
        BEGIN
            BEGIN TRY
                -- Parse XML Payload with QUOTED_IDENTIFIER ON
                DECLARE @UploadId NVARCHAR(100) = @MessageBody.value('(/Voter/UploadId)[1]', 'NVARCHAR(100)');
                DECLARE @FName NVARCHAR(100) = @MessageBody.value('(/Voter/FName)[1]', 'NVARCHAR(100)');
                DECLARE @LName NVARCHAR(100) = @MessageBody.value('(/Voter/LName)[1]', 'NVARCHAR(100)');
                DECLARE @LocationId INT = @MessageBody.value('(/Voter/LocationId)[1]', 'INT');
                DECLARE @WardId INT = @MessageBody.value('(/Voter/WardId)[1]', 'INT');
                DECLARE @DOB DATETIME = @MessageBody.value('(/Voter/DOB)[1]', 'DATETIME');
                DECLARE @Gender NVARCHAR(10) = @MessageBody.value('(/Voter/Gender)[1]', 'NVARCHAR(10)');
                DECLARE @ActionType NVARCHAR(50) = @MessageBody.value('(/Voter/ActionType)[1]', 'NVARCHAR(50)');
                DECLARE @UserId INT = @MessageBody.value('(/Voter/UserId)[1]', 'INT');
                DECLARE @DeviceId NVARCHAR(100) = @MessageBody.value('(/Voter/DeviceId)[1]', 'NVARCHAR(100)');
                DECLARE @SevisPassId NVARCHAR(50) = @MessageBody.value('(/Voter/SevisPassId)[1]', 'NVARCHAR(50)');
                DECLARE @SevisPassStatus NVARCHAR(50) = @MessageBody.value('(/Voter/SevisPassStatus)[1]', 'NVARCHAR(50)');

                -- 1. Check idempotency: If already processed, acknowledge and commit
                IF EXISTS (SELECT 1 FROM [dbo].[tblSyncLog] WHERE [UploadId] = @UploadId AND [Status] = 'SUCCESS')
                BEGIN
                    END CONVERSATION @ConversationHandle;
                    COMMIT TRANSACTION;
                    CONTINUE;
                END

                -- 2. Obtain atomic next Voter Number from Sequence
                DECLARE @NewVoterNumber BIGINT = NEXT VALUE FOR [dbo].[Seq_VoterNumber];
                DECLARE @GenderChar VARCHAR(1) = CASE WHEN UPPER(LEFT(LTRIM(ISNULL(@Gender, 'M')), 1)) = 'F' THEN 'F' ELSE 'M' END;

                -- Lookup Geo Hierarchy for User and RO Geo Area Assignment visibility
                DECLARE @LLGId INT = NULL, @DistrictId INT = NULL, @ProvinceId INT = NULL, @RegionId INT = NULL;
                SELECT TOP 1 
                    @LLGId = LLGId, 
                    @DistrictId = DistrictId, 
                    @ProvinceId = ProvinceId, 
                    @RegionId = RegionId
                FROM [pngec-core].[geo].[tblWards]
                WHERE WardId = @WardId;

                -- 3. Execute Insert into Staging tblroll
                INSERT INTO [pngec-staging].[dbo].[tblroll]
                (
                    [ElectorId], [RecordNo], [UploadId], [FName], [LName], [LocationId], [WardId],
                    [LLGId], [DistrictId], [ProvinceId], [RegionId],
                    [DOB], [Gender], [CreatedBy], [CreatedDate], [Status], [SevisPassId], [SevisPassStatus]
                )
                VALUES
                (
                    @NewVoterNumber, @NewVoterNumber, @UploadId, @FName, @LName, @LocationId, @WardId,
                    @LLGId, @DistrictId, @ProvinceId, @RegionId,
                    @DOB, @GenderChar, @UserId, GETDATE(), ISNULL(@ActionType, 'NEW'), @SevisPassId, @SevisPassStatus
                );

                -- 4. Record Success in tblSyncLog
                IF EXISTS (SELECT 1 FROM [dbo].[tblSyncLog] WHERE [UploadId] = @UploadId)
                BEGIN
                    UPDATE [dbo].[tblSyncLog]
                    SET [Status] = 'SUCCESS',
                        [ElectorId] = @NewVoterNumber,
                        [RecordNo] = @NewVoterNumber,
                        [ErrorMessage] = NULL
                    WHERE [UploadId] = @UploadId;
                END
                ELSE
                BEGIN
                    INSERT INTO [dbo].[tblSyncLog]
                        ([UploadId], [ElectorId], [RecordNo], [ActionType], [UserId], [DeviceId], [Status], [CreatedDate])
                    VALUES
                        (@UploadId, @NewVoterNumber, @NewVoterNumber, @ActionType, @UserId, @DeviceId, 'SUCCESS', GETUTCDATE());
                END

                END CONVERSATION @ConversationHandle;
                COMMIT TRANSACTION;
            END TRY
            BEGIN CATCH
                DECLARE @ErrMessage NVARCHAR(MAX) = ERROR_MESSAGE();
                DECLARE @ErrNum INT = ERROR_NUMBER();

                IF (XACT_STATE() <> 0)
                    ROLLBACK TRANSACTION;

                BEGIN TRY
                    INSERT INTO [dbo].[tblSyncInsertErrors]
                        ([ConversationHandle], [MessageTypeName], [MessageBody], [ErrorMessage], [ErrorNumber])
                    VALUES
                        (@ConversationHandle, @MessageTypeName, CAST(@MessageBody AS NVARCHAR(MAX)), @ErrMessage, @ErrNum);

                    UPDATE [dbo].[tblSyncLog]
                    SET [Status] = 'FAILED',
                        [ErrorMessage] = @ErrMessage
                    WHERE [UploadId] = @UploadId;
                END TRY
                BEGIN CATCH
                END CATCH
            END CATCH
        END
        ELSE
        BEGIN
            END CONVERSATION @ConversationHandle;
            COMMIT TRANSACTION;
        END
    END
END;
GO

-- 6. Create Queue with single serialized reader (MAX_QUEUE_READERS = 1)
IF NOT EXISTS (SELECT * FROM sys.service_queues WHERE name = 'SyncInsertQueue')
BEGIN
    CREATE QUEUE [dbo].[SyncInsertQueue]
    WITH STATUS = ON,
         RETENTION = OFF,
         ACTIVATION (
             STATUS = ON,
             PROCEDURE_NAME = [dbo].[sp_ProcessSyncInsert],
             MAX_QUEUE_READERS = 1,
             EXECUTE AS OWNER
         );
    PRINT 'Queue SyncInsertQueue created with MAX_QUEUE_READERS = 1.';
END
ELSE
BEGIN
    ALTER QUEUE [dbo].[SyncInsertQueue]
    WITH STATUS = ON,
         ACTIVATION (
             STATUS = ON,
             PROCEDURE_NAME = [dbo].[sp_ProcessSyncInsert],
             MAX_QUEUE_READERS = 1,
             EXECUTE AS OWNER
         );
    PRINT 'SyncInsertQueue activation updated.';
END
GO

-- 7. Create Service on Queue
IF NOT EXISTS (SELECT * FROM sys.services WHERE name = 'SyncInsertService')
BEGIN
    CREATE SERVICE [SyncInsertService]
    ON QUEUE [dbo].[SyncInsertQueue]
    ([//PNGEC/Sync/InsertContract]);
    PRINT 'Service SyncInsertService created.';
END
GO


GO

-- ===================================================================
-- SCRIPT: 03_Status_Based_Sync_Procedures.sql 
-- ===================================================================
-- =========================================================================================
-- PNGEC Phase 1 Migration: 03_Status_Based_Sync_Procedures.sql
-- Purpose: Modular status-based stored procedures replacing monolithic sp_SyncElectors
-- =========================================================================================

USE [pngec-core];
GO

-- 1. sp_Sync_New: Dedicated for New Enrolments with atomic idempotency
IF OBJECT_ID('dbo.sp_Sync_New', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_Sync_New;
GO

CREATE PROCEDURE dbo.sp_Sync_New
    @UploadId NVARCHAR(100),
    @FName NVARCHAR(100),
    @LName NVARCHAR(100),
    @LocationId INT,
    @WardId INT,
    @DOB DATETIME,
    @Gender NVARCHAR(10),
    @UserId INT,
    @DeviceId NVARCHAR(100) = NULL,
    @SevisPassId NVARCHAR(50) = NULL,
    @SevisPassStatus NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- A. Idempotency Check
    DECLARE @ExistingRecordNo BIGINT, @ExistingElectorId BIGINT, @ExistingStatus NVARCHAR(50);
    SELECT TOP 1 
        @ExistingRecordNo = RecordNo, 
        @ExistingElectorId = ElectorId, 
        @ExistingStatus = Status
    FROM dbo.tblSyncLog 
    WHERE UploadId = @UploadId;

    IF (@ExistingStatus = 'SUCCESS')
    BEGIN
        SELECT 1 AS IsSuccess, @ExistingElectorId AS ElectorId, @ExistingRecordNo AS RecordNo, 'ALREADY_PROCESSED' AS Message;
        RETURN;
    END

    -- B. Send Message to Service Broker Queue for atomic serialized processing
    BEGIN TRY
        DECLARE @InitConversation UNIQUEIDENTIFIER;
        DECLARE @Msg XML;

        SET @Msg = (
            SELECT 
                @UploadId AS UploadId,
                @FName AS FName,
                @LName AS LName,
                @LocationId AS LocationId,
                @WardId AS WardId,
                @DOB AS DOB,
                @Gender AS Gender,
                'NEW' AS ActionType,
                @UserId AS UserId,
                @DeviceId AS DeviceId,
                @SevisPassId AS SevisPassId,
                @SevisPassStatus AS SevisPassStatus
            FOR XML PATH('Voter')
        );

        BEGIN DIALOG CONVERSATION @InitConversation
            FROM SERVICE [SyncInsertService]
            TO SERVICE 'SyncInsertService'
            ON CONTRACT [//PNGEC/Sync/InsertContract]
            WITH ENCRYPTION = OFF;

        SEND ON CONVERSATION @InitConversation
            MESSAGE TYPE [//PNGEC/Sync/InsertMessage] (@Msg);

        -- Record initial state in tblSyncLog
        IF NOT EXISTS (SELECT 1 FROM dbo.tblSyncLog WHERE UploadId = @UploadId)
        BEGIN
            INSERT INTO dbo.tblSyncLog (UploadId, ActionType, UserId, DeviceId, Status, CreatedDate)
            VALUES (@UploadId, 'NEW', @UserId, @DeviceId, 'PENDING_QUEUE', GETUTCDATE());
        END

        SELECT 1 AS IsSuccess, 0 AS ElectorId, 0 AS RecordNo, 'QUEUED' AS Message;
    END TRY
    BEGIN CATCH
        DECLARE @ErrMsg NVARCHAR(MAX) = ERROR_MESSAGE();
        SELECT 0 AS IsSuccess, -1 AS ElectorId, 0 AS RecordNo, @ErrMsg AS Message;
    END CATCH
END;
GO

-- 2. sp_Sync_TransferIn: Dedicated for In-Ward Transfer Requests
IF OBJECT_ID('dbo.sp_Sync_TransferIn', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_Sync_TransferIn;
GO

CREATE PROCEDURE dbo.sp_Sync_TransferIn
    @UploadId NVARCHAR(100),
    @ElectorId BIGINT,
    @FromWardId INT,
    @ToWardId INT,
    @ToLocationId INT,
    @UserId INT,
    @DeviceId NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- A. Idempotency Check
    IF EXISTS (SELECT 1 FROM dbo.tblSyncLog WHERE UploadId = @UploadId AND Status = 'SUCCESS')
    BEGIN
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'ALREADY_PROCESSED' AS Message;
        RETURN;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Verify Elector Exists
        IF NOT EXISTS (SELECT 1 FROM dbo.tblroll WHERE ElectorId = @ElectorId)
        BEGIN
            ROLLBACK TRANSACTION;
            SELECT 0 AS IsSuccess, -3 AS ElectorId, 'Elector not found' AS Message;
            RETURN;
        END

        UPDATE dbo.tblroll
        SET 
            WardId = @ToWardId,
            LocationId = @ToLocationId,
            ModifiedBy = @UserId,
            ModifiedDate = GETDATE(),
            Status = 'TRANSFERRED_IN'
        WHERE ElectorId = @ElectorId;

        -- Audit in tblSyncLog
        INSERT INTO dbo.tblSyncLog (UploadId, ElectorId, ActionType, UserId, DeviceId, Status, CreatedDate)
        VALUES (@UploadId, @ElectorId, 'TRANSFER_IN', @UserId, @DeviceId, 'SUCCESS', GETUTCDATE());

        COMMIT TRANSACTION;
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'SUCCESS' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SELECT 0 AS IsSuccess, -5 AS ElectorId, ERROR_MESSAGE() AS Message;
    END CATCH
END;
GO

-- 3. sp_Sync_Update: Dedicated for Voter Demographic Corrections
IF OBJECT_ID('dbo.sp_Sync_Update', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_Sync_Update;
GO

CREATE PROCEDURE dbo.sp_Sync_Update
    @UploadId NVARCHAR(100),
    @ElectorId BIGINT,
    @FName NVARCHAR(100),
    @LName NVARCHAR(100),
    @DOB DATETIME,
    @Gender NVARCHAR(10),
    @LocationId INT,
    @UserId INT,
    @DeviceId NVARCHAR(100) = NULL,
    @SevisPassId NVARCHAR(50) = NULL,
    @SevisPassStatus NVARCHAR(50) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- A. Idempotency Check
    IF EXISTS (SELECT 1 FROM dbo.tblSyncLog WHERE UploadId = @UploadId AND Status = 'SUCCESS')
    BEGIN
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'ALREADY_PROCESSED' AS Message;
        RETURN;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM dbo.tblroll WHERE ElectorId = @ElectorId)
        BEGIN
            ROLLBACK TRANSACTION;
            SELECT 0 AS IsSuccess, -3 AS ElectorId, 'Elector not found' AS Message;
            RETURN;
        END

        UPDATE dbo.tblroll
        SET 
            FName = @FName,
            LName = @LName,
            DOB = @DOB,
            Gender = @Gender,
            LocationId = @LocationId,
            ModifiedBy = @UserId,
            ModifiedDate = GETDATE()
        WHERE ElectorId = @ElectorId;

        INSERT INTO dbo.tblSyncLog (UploadId, ElectorId, ActionType, UserId, DeviceId, Status, CreatedDate)
        VALUES (@UploadId, @ElectorId, 'UPDATE', @UserId, @DeviceId, 'SUCCESS', GETUTCDATE());

        COMMIT TRANSACTION;
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'SUCCESS' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SELECT 0 AS IsSuccess, -5 AS ElectorId, ERROR_MESSAGE() AS Message;
    END CATCH
END;
GO

-- 4. sp_Sync_StatusChange: Dedicated for GHOST, DECEASED, DUPLICATE, UNDERAGE, TRANSFERRED OUT
IF OBJECT_ID('dbo.sp_Sync_StatusChange', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_Sync_StatusChange;
GO

CREATE PROCEDURE dbo.sp_Sync_StatusChange
    @UploadId NVARCHAR(100),
    @ElectorId BIGINT,
    @NewStatus NVARCHAR(50),
    @Comment NVARCHAR(MAX) = NULL,
    @UserId INT,
    @DeviceId NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- A. Idempotency Check
    IF EXISTS (SELECT 1 FROM dbo.tblSyncLog WHERE UploadId = @UploadId AND Status = 'SUCCESS')
    BEGIN
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'ALREADY_PROCESSED' AS Message;
        RETURN;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM dbo.tblroll WHERE ElectorId = @ElectorId)
        BEGIN
            ROLLBACK TRANSACTION;
            SELECT 0 AS IsSuccess, -3 AS ElectorId, 'Elector not found' AS Message;
            RETURN;
        END

        UPDATE dbo.tblroll
        SET 
            Status = @NewStatus,
            ModifiedBy = @UserId,
            ModifiedDate = GETDATE()
        WHERE ElectorId = @ElectorId;

        INSERT INTO dbo.tblSyncLog (UploadId, ElectorId, ActionType, UserId, DeviceId, Status, ErrorMessage, CreatedDate)
        VALUES (@UploadId, @ElectorId, 'STATUS_CHANGE', @UserId, @DeviceId, 'SUCCESS', @Comment, GETUTCDATE());

        COMMIT TRANSACTION;
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'SUCCESS' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SELECT 0 AS IsSuccess, -5 AS ElectorId, ERROR_MESSAGE() AS Message;
    END CATCH
END;
GO


GO

-- ===================================================================
-- SCRIPT: 04_SevisPass_Schema_and_Audit.sql 
-- ===================================================================
-- =========================================================================================
-- PNGEC Phase 2 Migration: 04_SevisPass_Schema_and_Audit.sql
-- Purpose: Schema alterations for SevisPass digital identity fields and audit tracking table
-- =========================================================================================

USE [pngec-core];
GO

-- 1. Add SevisPass fields to [pngec-staging].[dbo].[tblroll] if not exists
IF EXISTS (SELECT * FROM [pngec-staging].sys.tables WHERE name = 'tblroll')
BEGIN
    IF NOT EXISTS (SELECT * FROM [pngec-staging].sys.columns WHERE object_id = OBJECT_ID('[pngec-staging].dbo.tblroll') AND name = 'SevisPassId')
    BEGIN
        ALTER TABLE [pngec-staging].[dbo].[tblroll] ADD [SevisPassId] NVARCHAR(50) NULL;
        PRINT 'Column SevisPassId added to [pngec-staging].[dbo].[tblroll].';
    END

    IF NOT EXISTS (SELECT * FROM [pngec-staging].sys.columns WHERE object_id = OBJECT_ID('[pngec-staging].dbo.tblroll') AND name = 'SevisPassStatus')
    BEGIN
        ALTER TABLE [pngec-staging].[dbo].[tblroll] ADD [SevisPassStatus] NVARCHAR(50) NULL DEFAULT 'Pending'; -- Verified, Mismatch, NotFound, Pending
        PRINT 'Column SevisPassStatus added to [pngec-staging].[dbo].[tblroll].';
    END

    IF NOT EXISTS (SELECT * FROM [pngec-staging].sys.columns WHERE object_id = OBJECT_ID('[pngec-staging].dbo.tblroll') AND name = 'SevisPassVerifiedDate')
    BEGIN
        ALTER TABLE [pngec-staging].[dbo].[tblroll] ADD [SevisPassVerifiedDate] DATETIME NULL;
        PRINT 'Column SevisPassVerifiedDate added to [pngec-staging].[dbo].[tblroll].';
    END

    IF NOT EXISTS (SELECT * FROM [pngec-staging].sys.columns WHERE object_id = OBJECT_ID('[pngec-staging].dbo.tblroll') AND name = 'SevisPassDiscrepancy')
    BEGIN
        ALTER TABLE [pngec-staging].[dbo].[tblroll] ADD [SevisPassDiscrepancy] NVARCHAR(MAX) NULL;
        PRINT 'Column SevisPassDiscrepancy added to [pngec-staging].[dbo].[tblroll].';
    END
END
GO

-- 2. Create Audit Log for SevisPass Verifications
IF NOT EXISTS (SELECT * FROM sys.tables WHERE name = 'tblSevisPassAudit')
BEGIN
    CREATE TABLE [dbo].[tblSevisPassAudit](
        [AuditId] BIGINT IDENTITY(1,1) NOT NULL PRIMARY KEY,
        [ElectorId] BIGINT NULL,
        [SevisPassId] NVARCHAR(50) NOT NULL,
        [VoterFullName] NVARCHAR(200) NULL,
        [ConsentObtained] BIT NOT NULL DEFAULT 1,
        [VerificationStatus] NVARCHAR(50) NOT NULL, -- Verified, Mismatch, NotFound, Simulated
        [DiscrepancyDetails] NVARCHAR(MAX) NULL,
        [VerifiedByUserId] INT NULL,
        [DeviceId] NVARCHAR(100) NULL,
        [VerifiedTimestamp] DATETIME NOT NULL DEFAULT GETUTCDATE()
    );

    CREATE INDEX [IX_tblSevisPassAudit_SevisPassId] ON [dbo].[tblSevisPassAudit]([SevisPassId]);
    CREATE INDEX [IX_tblSevisPassAudit_ElectorId] ON [dbo].[tblSevisPassAudit]([ElectorId]);
    PRINT 'tblSevisPassAudit created successfully.';
END
GO


GO

-- ===================================================================
-- SCRIPT: 05_Update_sp_GetAllVoter_For_SevisPass.sql 
-- ===================================================================
USE [pngec-core];
GO

-- Ensure pngec-final also has SevisPass columns if it exists
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = 'pngec-final')
BEGIN
    IF NOT EXISTS (SELECT 1 FROM [pngec-final].sys.columns WHERE object_id = OBJECT_ID('[pngec-final].dbo.tblroll') AND name = 'SevisPassId')
    BEGIN
        ALTER TABLE [pngec-final].dbo.tblroll ADD
            SevisPassId NVARCHAR(50) NULL,
            SevisPassStatus NVARCHAR(20) NULL,
            SevisPassVerifiedDate DATETIME NULL,
            SevisPassDiscrepancy NVARCHAR(500) NULL;
        PRINT 'Added SevisPass columns to [pngec-final].dbo.tblroll';
    END
END
GO

-- Alter sp_GetAllVoter to include SevisPass fields in voter roll query
CREATE OR ALTER PROCEDURE [dbo].[sp_GetAllVoter]
	@DatabaseName	VARCHAR(100),
	@PageNo			INT				= 1,
	@PageSize		INT				= 10,
	@KeyWord		VARCHAR(100)	= NULL,
	@SortField		VARCHAR(100)	= 'ElectorId',
	@SortOrder		VARCHAR(5)		= 'DESC',
	@FiledName		VARCHAR(100)	= NULL,
	@FiledValue		VARCHAR(100)	= NULL,
	@LName			VARCHAR(100)	= NULL,
	@FName			VARCHAR(100)	= NULL,
	@Gender			VARCHAR(100)	= NULL,
	@ClanId			INT				= NULL,
	@GeoClanId		INT				= NULL,
	@ApprovalStatus	VARCHAR(100)	= NULL,
	@GeoName		VARCHAR(25)		= NULL,
	@GeoId			INT				= NULL,
	@LoggedUserId	INT
AS
BEGIN
	SET NOCOUNT ON;

	DECLARE @strSQL NVARCHAR(MAX) 
	DECLARE @SelectQuery NVARCHAR(MAX)
	DECLARE @Database NVARCHAR(100)

	SET @Database = CASE
		WHEN @DatabaseName = 'Staging' THEN 'pngec-staging'
		WHEN @DatabaseName = 'Preliminary' THEN 'pngec-preliminary'
		WHEN @DatabaseName = 'Final' THEN 'pngec-final'
		ELSE 'pngec-staging'
	END

	DECLARE @RecordType NVARCHAR(1000);

	IF @DatabaseName = 'Staging' OR @DatabaseName = 'Preliminary'
		BEGIN
			SET @RecordType = 'CASE
			WHEN (ISNULL([IsApproved], 0) = 0 AND ISNULL([IsRejected], 0) = 0 AND ISNULL([IsRejectedByRD], 0) = 0) THEN ''NORMAL''
			WHEN (ISNULL([IsApproved], 0) = 1 AND ISNULL([IsRejected], 0) = 0 AND ISNULL([IsRejectedByRD], 0) = 0) THEN ''APPROVED''
			WHEN (ISNULL([IsApproved], 0) = 0 AND ISNULL([IsRejected], 0) = 1 AND ISNULL([IsRejectedByRD], 0) = 0) THEN ''REJECTED''
			WHEN (ISNULL([IsApproved], 0) = 0 AND ISNULL([IsRejected], 0) = 0 AND ISNULL([IsRejectedByRD], 0) = 1) THEN ''REJECTED BY RD''
			Else ''-''
			END AS RecordType,'
		END
	ELSE
		SET @RecordType = ''
		
	DECLARE @Condition NVARCHAR(500);
	SET @Condition = (SELECT dbo.GetUserAssignGeoArea(@LoggedUserId, @GeoName, @GeoId))

	DECLARE @SubCondition NVARCHAR(MAX);
	IF (@FiledValue = 'TRANSFER OUT with FORM 11')
	BEGIN
		IF @Condition <> ''
		BEGIN
			SET @SubCondition = CASE
				WHEN @FiledName = 'Status' THEN ' AND (Roll.[Status] IN (''TRANSFERRED OUT'')) AND ISNULL(Roll.TransferInLocationId,0) > 0'
				ELSE ''
			END
		END
		ELSE
		BEGIN
			SET @SubCondition = CASE
				WHEN @FiledName = 'Status' THEN ' (Roll.[Status] IN (''TRANSFERRED OUT'')) AND ISNULL(Roll.TransferInLocationId,0) > 0'
				ELSE ''
			END
		END		
	END
	ELSE IF (@FiledValue = 'TRANSFER OUT without FORM 11')
	BEGIN
		IF @Condition <> ''
		BEGIN
			SET @SubCondition = CASE
				WHEN @FiledName = 'Status' THEN ' AND (Roll.[Status] IN (''TRANSFERRED OUT'')) AND ISNULL(Roll.TransferInLocationId,0) = 0'
				ELSE ''
			END
		END
		ELSE
		BEGIN
			SET @SubCondition = CASE
				WHEN @FiledName = 'Status' THEN ' (Roll.[Status] IN (''TRANSFERRED OUT'')) AND ISNULL(Roll.TransferInLocationId,0) = 0'
				ELSE ''
			END
		END
	END
	ELSE IF (@FiledValue <> 'ALL' AND @FiledValue <> 'WARD ROLL' AND @FiledValue <> 'MKA WARD ROLL' AND @FiledValue <> 'DELETED')
		BEGIN
			-- Whitelist allowed search field names to prevent column identifier injection
			IF @FiledName = 'Status'
			BEGIN
				IF @Condition <> ''
					SET @SubCondition = ' AND Roll.[Status] = @pFiledValue'
				ELSE
					SET @SubCondition = ' Roll.[Status] = @pFiledValue'
			END
			ELSE IF @FiledName = 'SevisPass'
			BEGIN
				IF @Condition <> ''
					SET @SubCondition = ' AND Roll.[SevisPassStatus] = @pFiledValue'
				ELSE
					SET @SubCondition = ' Roll.[SevisPassStatus] = @pFiledValue'
			END
			ELSE
			BEGIN
				SET @SubCondition = ''
			END
		END
	ELSE IF (@FiledValue = 'WARD ROLL' OR @FiledValue = 'MKA WARD ROLL')
		BEGIN
			IF @Condition <> ''
				BEGIN
					SET @SubCondition = CASE
						WHEN @FiledName = 'Status' THEN ' AND (Roll.[Status] = ''OLD'' OR Roll.[Status] = ''NEW'' OR Roll.[Status] = ''UPDATED'' OR Roll.[Status] = ''TRANSFERRED IN'')'
						ELSE ''
					END
				END
			ELSE
				BEGIN
					SET @SubCondition = CASE
						WHEN @FiledName = 'Status' THEN ' (Roll.[Status] = ''OLD'' OR Roll.[Status] = ''NEW'' OR Roll.[Status] = ''UPDATED'' OR Roll.[Status] = ''TRANSFERRED IN'')'
						ELSE ''
					END
				END
		END
	ELSE IF (@FiledValue = 'DELETED')
		BEGIN
			IF @Condition <> ''
				BEGIN
					SET @SubCondition = CASE
						WHEN @FiledName = 'Status' THEN ' AND (Roll.[Status] = ''TRANSFERRED OUT'' OR Roll.[Status] = ''GHOST'' OR Roll.[Status] = ''DELETED'' OR Roll.[Status] = ''DUPLICATE'' OR Roll.[Status] = ''DECEASED'' OR Roll.[Status] = ''UNDER AGE'')'
						ELSE ''
					END
				END
			ELSE
				BEGIN
					SET @SubCondition = CASE
						WHEN @FiledName = 'Status' THEN ' (Roll.[Status] = ''TRANSFERRED OUT'' OR Roll.[Status] = ''GHOST'' OR Roll.[Status] = ''DELETED'' OR Roll.[Status] = ''DUPLICATE'' OR Roll.[Status] = ''DECEASED'' OR Roll.[Status] = ''UNDER AGE'')'
						ELSE ''
					END
				END
		END
	ELSE
		BEGIN
			SET @SubCondition = ''
		END

	DECLARE @GenderCondition VARCHAR(500);
	IF @Gender = 'M' OR @Gender = 'F'
	BEGIN
		SET @GenderCondition = ' AND Roll.[Gender] = @pGender'
	END
	ELSE IF @Gender = 'O'
	BEGIN
		SET @GenderCondition = ' AND (ISNULL(Roll.Gender,'''') <> ''M'' AND ISNULL(Roll.Gender,'''') <> ''F'')'
	END
	ELSE
	BEGIN
		SET @GenderCondition = ''
	END

	DECLARE @ClanCondition VARCHAR(500);
	IF @ClanId > 0
	BEGIN
		SET @ClanCondition = ' AND Roll.[MKAClanId] = @pClanId'
	END
	ELSE
	BEGIN
		SET @ClanCondition = ''
	END

	DECLARE @GeoClanCondition NVARCHAR(500);
	IF @GeoClanId > 0
	BEGIN
		SET @GeoClanCondition = ' AND Roll.[ClanId] = @pGeoClanId'
	END
	ELSE
	BEGIN
		SET @GeoClanCondition = ''
	END

	DECLARE @ApprovalCondition NVARCHAR(500);
	SET @ApprovalCondition = CASE
		WHEN @ApprovalStatus = 'APPROVED' THEN ' AND (ISNULL([IsApproved], 0) = 1 AND ISNULL([IsRejected], 0) = 0 AND ISNULL([IsRejectedByRD], 0) = 0)'
		WHEN @ApprovalStatus = 'REJECTED' THEN ' AND (ISNULL([IsApproved], 0) = 0 AND ISNULL([IsRejected], 0) = 1 AND ISNULL([IsRejectedByRD], 0) = 0)'
		WHEN @ApprovalStatus = 'YET TO BE APPROVED' THEN ' AND (ISNULL([IsApproved], 0) = 0 AND ISNULL([IsRejected], 0) = 0 AND ISNULL([IsRejectedByRD], 0) = 0)'
		ELSE ''
	END

	DECLARE @GeoClanConditionSelectFirst NVARCHAR(500);
	SET @GeoClanConditionSelectFirst = ' SELECT '

	SET @SelectQuery = @GeoClanConditionSelectFirst
	SET @SelectQuery = @SelectQuery + '
							Roll.[ElectorId],
							Roll.[OldElectorID],
							Roll.[LocationId],
							Roll.[WardId],
							Roll.[LLGId],
							Roll.[DistrictId],
							Roll.[ProvinceId],
							Roll.[RegionId],
							Roll.[MKALocationId],
							Roll.[MKAWardId],
							Roll.[MKALLGId],
							Roll.[MKADistrictId],
							Roll.[MKAClanId],
							Roll.[LName],
							Roll.[FName],
							Roll.[Gender],
							Roll.[DOB],
							Roll.[isYOB],
							Roll.[isPWD],
							Roll.[FatherLName],
							Roll.[FatherFName],
							Roll.[MotherLName],
							Roll.[MotherFName],
							Roll.[ProvOfBirthFK],
							Roll.[PlaceOfBirth],
							Roll.[OccupationFK],
							Roll.[ClanFK],
							Roll.[SubClan],
							Roll.[Address],
							Roll.[NatID],
							Roll.[NatIDRecordNo],
							Roll.[Status],
							Roll.[HouseFK],
							Roll.[HouseSortOrder],
							Roll.[FamilyFK],
							Roll.[FamilySortOrder],
							Roll.[changed],
							Roll.[dpo],
							Roll.[posted],
							Roll.[gps],
							Roll.[Lat],
							Roll.[Long],
							Roll.[FamilyNumber],
							Roll.[FamilyName],
							Roll.[OpenElectorate],
							Roll.[Clan],
							Roll.[RestHouse],
							Roll.[SectionNo],
							Roll.[LotNo],
							Roll.[StreetName],
							Roll.[SuburbTownSettlement],
							Roll.[Comment],
							Roll.[ElectorProfileImage],
							Roll.[ElectorFormImage],
							Roll.[EnrolmentFormNumber],
							Roll.[DuplicateId],
							Roll.[AuditDescription],
							Roll.[HasTransferInForm11],
							Roll.[TransferInRegionId],
							Roll.[TransferInProvinceId],
							Roll.[TransferInDistrictId],
							Roll.[TransferInLLGId],
							Roll.[TransferInWardId],
							Roll.[TransferInLocationId],
							Roll.[TransferOutRegionId],
							Roll.[TransferOutProvinceId],
							Roll.[TransferOutDistrictId],
							Roll.[TransferOutLLGId],
							Roll.[TransferOutWardId],
							Roll.[TransferOutLocationId],
							Roll.[Religion],
							ISNULL(Roll.[UploadId], '''') AS UploadId,
							ISNULL(Roll.[SevisPassId], '''') AS SevisPassId,
							ISNULL(Roll.[SevisPassStatus], '''') AS SevisPassStatus,
							Roll.[SevisPassVerifiedDate],
							ISNULL(Roll.[SevisPassDiscrepancy], '''') AS SevisPassDiscrepancy,
							O.[OccupationName] AS Occupation,
							P.[ProvinceName] AS ProvinceName,
							PBirth.[ProvinceName] AS ProvinceOfBirth,
							D.[DistrictName] AS DistrictName,
							LL.[LLGName] AS LLGName,
							CAST(ISNULL(W.[WardNumber],'''') AS VARCHAR(25)) + '' - '' + W.[WardName] AS WardName,
							L.[LocationName] AS LocationName,
							DM.[DistrictName] AS MKADistrictName,
							LLM.[LLGName] AS MKALLGName,
							WM.[WardName] AS MKAWardName,
							LM.[LocationName] AS MKALocationName,
							IIF(Roll.[IsRejected]=1,''Rejected'',IIF(Roll.[IsApproved]=1,''Approved'','''')) AS IsApproveOrReject,
							Roll.[ModifiedDate],
							U.[FirstName] + '' '' + U.[LastName] AS ModifiedByName,
							Roll.[ARLat],
							Roll.[ARLong],
							Roll.[RejectedReason],
							CL.ClanName,
							CL.ClanId AS GeoClanID,
							' + @RecordType + '
							ROW_NUMBER() OVER (ORDER BY Roll.[LName] ASC, Roll.[FName] ASC) AS [RowNo]
						FROM [' + @Database + '].[dbo].[tblRoll] AS Roll WITH (NOLOCK)
						LEFT JOIN [dbo].[tblOccupations] AS O WITH(NOLOCK) ON O.[OccupationPK] = Roll.[OccupationFK]
						LEFT JOIN [geo].[tblProvinces] AS P WITH(NOLOCK) ON P.[ProvinceId] = Roll.[ProvinceId]
						LEFT JOIN [geo].[tblProvinces] AS PBirth WITH(NOLOCK) ON PBirth.[ProvinceId] = Roll.[ProvOfBirthFK]
						LEFT JOIN [geo].[tblDistricts] AS D WITH(NOLOCK) ON D.[DistrictId] = Roll.[DistrictId]
						LEFT JOIN [geo].[tblLLGs] AS LL WITH(NOLOCK) ON LL.[LLGId] = Roll.[LLGId]
						LEFT JOIN [geo].[tblWards] AS W WITH(NOLOCK) ON W.[WardId] = Roll.[WardId]
						LEFT JOIN [geo].[tblLocations] AS L WITH(NOLOCK) ON L.[LocationId] = Roll.[LocationId]
						LEFT JOIN [geo].[tblMKADistrict] AS DM WITH(NOLOCK) ON DM.[DistrictId] = Roll.[MKADistrictId] 
						LEFT JOIN [geo].[tblMKALLGs] AS LLM WITH(NOLOCK) ON LLM.[LLGId] = Roll.[MKALLGId]
						LEFT JOIN [geo].[tblMKAWards] AS WM WITH(NOLOCK) ON WM.[WardId] = Roll.[MKAWardId]
						LEFT JOIN [geo].[tblMKALocations] AS LM WITH(NOLOCK) ON LM.[LocationId] = Roll.[MKALocationId]
						LEFT JOIN [geo].[tblMKAClan] AS C WITH(NOLOCK) ON C.[ClanId] = Roll.[MKAClanId]
						LEFT JOIN [pngec-core].[user].[Users] AS U WITH(NOLOCK) ON U.[UserId] = Roll.[ModifiedBy]
						LEFT JOIN [geo].[tblClan] AS CL WITH(NOLOCK) ON CL.[ClanId] = Roll.[ClanId]
						WHERE ' + @Condition + @SubCondition + @GenderCondition + @ApprovalCondition + @ClanCondition +  @GeoClanCondition

	-- Parameterized safe LIKE filters (prevent SQL injection)
	IF @KeyWord IS NOT NULL AND @KeyWord <> ''
	BEGIN
		SET @SelectQuery = @SelectQuery + ' AND (Roll.[FName] LIKE @pKeyWord + ''%'' OR Roll.[LName] LIKE @pKeyWord + ''%'' OR (Roll.[LName] + '' '' + Roll.[FName]) LIKE @pKeyWord + ''%'')'
	END

	IF (@FName IS NOT NULL AND @FName <> '') AND (@LName IS NOT NULL AND @LName <> '')
	BEGIN
		SET @SelectQuery = @SelectQuery + ' AND (Roll.[FName] LIKE @pFName + ''%'' AND Roll.[LName] LIKE @pLName + ''%'')'
	END
	ELSE IF @FName IS NOT NULL AND @FName <> ''
	BEGIN
		SET @SelectQuery = @SelectQuery + ' AND (Roll.[FName] LIKE @pFName + ''%'')'
	END
	ELSE IF @LName IS NOT NULL AND @LName <> ''
	BEGIN
		SET @SelectQuery = @SelectQuery + ' AND (Roll.[LName] LIKE @pLName + ''%'')'
	END
	
	SET @strSQL  =	'SELECT * FROM (' + @SelectQuery + ') Result'
	
	DECLARE @MinRow INT = (@PageNo - 1) * @PageSize;
	DECLARE @MaxRow INT = @PageNo * @PageSize + 1;
						
	IF (@PageSize > 0)
	BEGIN
		SET @strSQL  =	@strSQL  + ' WHERE [Result].[RowNo] > @pMinRow AND [Result].[RowNo] < @pMaxRow'
	END

	DECLARE @ParamDef NVARCHAR(MAX) = N'@pKeyWord VARCHAR(100), @pFName VARCHAR(100), @pLName VARCHAR(100), @pGender VARCHAR(100), @pClanId INT, @pGeoClanId INT, @pFiledValue VARCHAR(100), @pMinRow INT, @pMaxRow INT';

	EXEC sp_executesql @strSQL, @ParamDef,
		@pKeyWord = @KeyWord,
		@pFName = @FName,
		@pLName = @LName,
		@pGender = @Gender,
		@pClanId = @ClanId,
		@pGeoClanId = @GeoClanId,
		@pFiledValue = @FiledValue,
		@pMinRow = @MinRow,
		@pMaxRow = @MaxRow;
	
	SET @strSQL  =	'SELECT COUNT(1) AS TotalRecordCount FROM (' + @SelectQuery + ') Result'
	
	EXEC sp_executesql @strSQL, @ParamDef,
		@pKeyWord = @KeyWord,
		@pFName = @FName,
		@pLName = @LName,
		@pGender = @Gender,
		@pClanId = @ClanId,
		@pGeoClanId = @GeoClanId,
		@pFiledValue = @FiledValue,
		@pMinRow = @MinRow,
		@pMaxRow = @MaxRow;
END
GO


GO

-- ===================================================================
-- SCRIPT: 06_Add_Missing_Roll_Columns.sql 
-- ===================================================================
-- Add missing columns to pngec-staging.dbo.tblroll
USE [pngec-staging];
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SevisPassDiscrepancy')
    ALTER TABLE dbo.tblroll ADD SevisPassDiscrepancy NVARCHAR(500) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'ARLat')
    ALTER TABLE dbo.tblroll ADD ARLat FLOAT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'ARLong')
    ALTER TABLE dbo.tblroll ADD ARLong FLOAT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'RejectedReason')
    ALTER TABLE dbo.tblroll ADD RejectedReason NVARCHAR(500) NULL;
GO

-- Add missing columns to pngec-final.dbo.tblroll
USE [pngec-final];
GO

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SevisPassDiscrepancy')
    ALTER TABLE dbo.tblroll ADD SevisPassDiscrepancy NVARCHAR(500) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'ARLat')
    ALTER TABLE dbo.tblroll ADD ARLat FLOAT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'ARLong')
    ALTER TABLE dbo.tblroll ADD ARLong FLOAT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'RejectedReason')
    ALTER TABLE dbo.tblroll ADD RejectedReason NVARCHAR(500) NULL;
GO

PRINT 'Successfully updated tables with all required columns!';


GO

-- ===================================================================
-- SCRIPT: 07_Enhance_Sync_All_Demographics.sql 
-- ===================================================================
-- =========================================================================================
-- PNGEC Phase 1 & 2: 07_Enhance_Sync_All_Demographics.sql
-- Purpose: Complete demographic and extended fields synchronization for Voter Roll
-- =========================================================================================

USE [pngec-core];
GO

-- 1. Ensure Queue activation is paused temporarily while updating sp_ProcessSyncInsert
ALTER QUEUE [dbo].[SyncInsertQueue] WITH ACTIVATION (STATUS = OFF);
GO

-- 2. Update sp_ProcessSyncInsert with all 40+ demographic columns
IF OBJECT_ID('dbo.sp_ProcessSyncInsert', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_ProcessSyncInsert;
GO

SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE PROCEDURE dbo.sp_ProcessSyncInsert
AS
BEGIN
    SET NOCOUNT ON;
    SET QUOTED_IDENTIFIER ON;
    SET ANSI_NULLS ON;

    DECLARE @ConversationHandle UNIQUEIDENTIFIER;
    DECLARE @MessageTypeName sysname;
    DECLARE @MessageBody XML;

    WHILE (1 = 1)
    BEGIN
        BEGIN TRANSACTION;

        WAITFOR
        (
            RECEIVE TOP(1)
                @ConversationHandle = conversation_handle,
                @MessageTypeName = message_type_name,
                @MessageBody = CAST(message_body AS XML)
            FROM [dbo].[SyncInsertQueue]
        ), TIMEOUT 3000;

        -- If queue is empty, exit loop
        IF (@@ROWCOUNT = 0)
        BEGIN
            ROLLBACK TRANSACTION;
            BREAK;
        END

        IF (@MessageTypeName = '//PNGEC/Sync/InsertMessage')
        BEGIN
            BEGIN TRY
                -- Parse XML Payload
                DECLARE @UploadId NVARCHAR(100) = @MessageBody.value('(/Voter/UploadId)[1]', 'NVARCHAR(100)');
                DECLARE @FName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/FName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @LName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/LName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @LocationId INT = @MessageBody.value('(/Voter/LocationId)[1]', 'INT');
                DECLARE @WardId INT = @MessageBody.value('(/Voter/WardId)[1]', 'INT');
                DECLARE @DOB DATETIME = @MessageBody.value('(/Voter/DOB)[1]', 'DATETIME');
                DECLARE @Gender NVARCHAR(10) = @MessageBody.value('(/Voter/Gender)[1]', 'NVARCHAR(10)');
                DECLARE @ActionType NVARCHAR(50) = @MessageBody.value('(/Voter/ActionType)[1]', 'NVARCHAR(50)');
                DECLARE @UserId INT = @MessageBody.value('(/Voter/UserId)[1]', 'INT');
                DECLARE @DeviceId NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/DeviceId)[1]', 'NVARCHAR(100)'), '');
                DECLARE @SevisPassId NVARCHAR(50) = NULLIF(@MessageBody.value('(/Voter/SevisPassId)[1]', 'NVARCHAR(50)'), '');
                DECLARE @SevisPassStatus NVARCHAR(50) = NULLIF(@MessageBody.value('(/Voter/SevisPassStatus)[1]', 'NVARCHAR(50)'), '');

                -- Extended Demographic & Personal Fields
                DECLARE @FatherFName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/FatherFName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @FatherLName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/FatherLName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @MotherFName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/MotherFName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @MotherLName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/MotherLName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @ProvOfBirthFK INT = @MessageBody.value('(/Voter/ProvOfBirthFK)[1]', 'INT');
                DECLARE @PlaceOfBirth NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/PlaceOfBirth)[1]', 'NVARCHAR(100)'), '');
                DECLARE @OccupationFK INT = @MessageBody.value('(/Voter/OccupationFK)[1]', 'INT');
                DECLARE @ClanFK INT = @MessageBody.value('(/Voter/ClanFK)[1]', 'INT');
                DECLARE @Clan NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/Clan)[1]', 'NVARCHAR(100)'), '');
                DECLARE @SubClan NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/SubClan)[1]', 'NVARCHAR(100)'), '');
                DECLARE @Address NVARCHAR(250) = NULLIF(@MessageBody.value('(/Voter/Address)[1]', 'NVARCHAR(250)'), '');
                DECLARE @NatID NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/NatID)[1]', 'NVARCHAR(100)'), '');
                DECLARE @NatIDRecordNo NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/NatIDRecordNo)[1]', 'NVARCHAR(100)'), '');
                DECLARE @HouseFK INT = @MessageBody.value('(/Voter/HouseFK)[1]', 'INT');
                DECLARE @HouseSortOrder INT = @MessageBody.value('(/Voter/HouseSortOrder)[1]', 'INT');
                DECLARE @FamilyFK INT = @MessageBody.value('(/Voter/FamilyFK)[1]', 'INT');
                DECLARE @FamilySortOrder INT = @MessageBody.value('(/Voter/FamilySortOrder)[1]', 'INT');
                DECLARE @FamilyNumber NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/FamilyNumber)[1]', 'NVARCHAR(100)'), '');
                DECLARE @FamilyName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/FamilyName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @OpenElectorate NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/OpenElectorate)[1]', 'NVARCHAR(100)'), '');
                DECLARE @RestHouse NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/RestHouse)[1]', 'NVARCHAR(100)'), '');
                DECLARE @SectionNo NVARCHAR(50) = NULLIF(@MessageBody.value('(/Voter/SectionNo)[1]', 'NVARCHAR(50)'), '');
                DECLARE @LotNo NVARCHAR(50) = NULLIF(@MessageBody.value('(/Voter/LotNo)[1]', 'NVARCHAR(50)'), '');
                DECLARE @StreetName NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/StreetName)[1]', 'NVARCHAR(100)'), '');
                DECLARE @SuburbTownSettlement NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/SuburbTownSettlement)[1]', 'NVARCHAR(100)'), '');
                DECLARE @Comment NVARCHAR(MAX) = NULLIF(@MessageBody.value('(/Voter/Comment)[1]', 'NVARCHAR(MAX)'), '');
                DECLARE @Lat DECIMAL(18,6) = @MessageBody.value('(/Voter/Lat)[1]', 'DECIMAL(18,6)');
                DECLARE @Long DECIMAL(18,6) = @MessageBody.value('(/Voter/Long)[1]', 'DECIMAL(18,6)');
                DECLARE @Religion NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/Religion)[1]', 'NVARCHAR(100)'), '');
                DECLARE @ClanId INT = @MessageBody.value('(/Voter/ClanId)[1]', 'INT');
                DECLARE @EnrolmentFormNumber NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/EnrolmentFormNumber)[1]', 'NVARCHAR(100)'), '');
                DECLARE @EnrolmentFormType NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/EnrolmentFormType)[1]', 'NVARCHAR(100)'), '');
                DECLARE @TempElectorId INT = @MessageBody.value('(/Voter/TempElectorId)[1]', 'INT');
                DECLARE @isYOB BIT = @MessageBody.value('(/Voter/isYOB)[1]', 'BIT');
                DECLARE @isPWD BIT = @MessageBody.value('(/Voter/isPWD)[1]', 'BIT');
                DECLARE @dpo NVARCHAR(100) = NULLIF(@MessageBody.value('(/Voter/dpo)[1]', 'NVARCHAR(100)'), '');
                DECLARE @ElectorProfileImage NVARCHAR(250) = NULLIF(@MessageBody.value('(/Voter/ElectorProfileImage)[1]', 'NVARCHAR(250)'), '');
                DECLARE @ElectorFormImage NVARCHAR(250) = NULLIF(@MessageBody.value('(/Voter/ElectorFormImage)[1]', 'NVARCHAR(250)'), '');
                DECLARE @MKALocationId INT = @MessageBody.value('(/Voter/MKALocationId)[1]', 'INT');
                DECLARE @MKAWardId INT = @MessageBody.value('(/Voter/MKAWardId)[1]', 'INT');
                DECLARE @MKALLGId INT = @MessageBody.value('(/Voter/MKALLGId)[1]', 'INT');
                DECLARE @MKADistrictId INT = @MessageBody.value('(/Voter/MKADistrictId)[1]', 'INT');
                DECLARE @MKAClanId INT = @MessageBody.value('(/Voter/MKAClanId)[1]', 'INT');

                -- 1. Check idempotency: If already processed, acknowledge and commit
                IF EXISTS (SELECT 1 FROM [dbo].[tblSyncLog] WHERE [UploadId] = @UploadId AND [Status] = 'SUCCESS')
                BEGIN
                    END CONVERSATION @ConversationHandle;
                    COMMIT TRANSACTION;
                    CONTINUE;
                END

                -- 2. Obtain atomic next Voter Number from Sequence
                DECLARE @NewVoterNumber BIGINT = NEXT VALUE FOR [dbo].[Seq_VoterNumber];
                DECLARE @GenderChar VARCHAR(1) = CASE WHEN UPPER(LEFT(LTRIM(ISNULL(@Gender, 'M')), 1)) = 'F' THEN 'F' ELSE 'M' END;

                -- Lookup Geo Hierarchy for User and RO Geo Area Assignment visibility
                DECLARE @EffectiveWard INT = ISNULL(@WardId, @MKAWardId);
                DECLARE @LLGId INT = NULL, @DistrictId INT = NULL, @ProvinceId INT = NULL, @RegionId INT = NULL;
                SELECT TOP 1 
                    @LLGId = LLGId, 
                    @DistrictId = DistrictId, 
                    @ProvinceId = ProvinceId, 
                    @RegionId = RegionId
                FROM [pngec-core].[geo].[tblWards]
                WHERE WardId = @EffectiveWard;

                -- 3. Execute Insert into Staging tblroll with full columns
                INSERT INTO [pngec-staging].[dbo].[tblroll]
                (
                    [ElectorId], [RecordNo], [UploadId], [FName], [LName], [LocationId], [WardId],
                    [LLGId], [DistrictId], [ProvinceId], [RegionId],
                    [DOB], [Gender], [CreatedBy], [CreatedDate], [Status], [SevisPassId], [SevisPassStatus],
                    [FatherFName], [FatherLName], [MotherFName], [MotherLName],
                    [ProvOfBirthFK], [PlaceOfBirth], [OccupationFK], [ClanFK], [Clan], [SubClan],
                    [Address], [NatID], [NatIDRecordNo], [HouseFK], [HouseSortOrder],
                    [FamilyFK], [FamilySortOrder], [FamilyNumber], [FamilyName],
                    [OpenElectorate], [RestHouse], [SectionNo], [LotNo], [StreetName], [SuburbTownSettlement],
                    [Comment], [Lat], [Long], [Religion], [ClanId],
                    [EnrolmentFormNumber], [EnrolmentFormType], [TempElectorId],
                    [isYOB], [isPWD], [dpo], [ElectorProfileImage], [ElectorFormImage],
                    [MKALocationId], [MKAWardId], [MKALLGId], [MKADistrictId], [MKAClanId]
                )
                VALUES
                (
                    @NewVoterNumber, @NewVoterNumber, @UploadId, @FName, @LName, @LocationId, @WardId,
                    @LLGId, @DistrictId, @ProvinceId, @RegionId,
                    @DOB, @GenderChar, @UserId, GETDATE(), ISNULL(@ActionType, 'NEW'), @SevisPassId, @SevisPassStatus,
                    @FatherFName, @FatherLName, @MotherFName, @MotherLName,
                    @ProvOfBirthFK, @PlaceOfBirth, @OccupationFK, @ClanFK, @Clan, @SubClan,
                    @Address, @NatID, @NatIDRecordNo, @HouseFK, @HouseSortOrder,
                    @FamilyFK, @FamilySortOrder, @FamilyNumber, @FamilyName,
                    @OpenElectorate, @RestHouse, @SectionNo, @LotNo, @StreetName, @SuburbTownSettlement,
                    @Comment, @Lat, @Long, @Religion, @ClanId,
                    @EnrolmentFormNumber, @EnrolmentFormType, @TempElectorId,
                    ISNULL(@isYOB, 0), ISNULL(@isPWD, 0), @dpo, @ElectorProfileImage, @ElectorFormImage,
                    @MKALocationId, @MKAWardId, @MKALLGId, @MKADistrictId, @MKAClanId
                );

                -- 4. Record Success in tblSyncLog
                IF EXISTS (SELECT 1 FROM [dbo].[tblSyncLog] WHERE [UploadId] = @UploadId)
                BEGIN
                    UPDATE [dbo].[tblSyncLog]
                    SET [Status] = 'SUCCESS',
                        [ElectorId] = @NewVoterNumber,
                        [RecordNo] = @NewVoterNumber,
                        [ErrorMessage] = NULL
                    WHERE [UploadId] = @UploadId;
                END
                ELSE
                BEGIN
                    INSERT INTO [dbo].[tblSyncLog]
                        ([UploadId], [ElectorId], [RecordNo], [ActionType], [UserId], [DeviceId], [Status], [CreatedDate])
                    VALUES
                        (@UploadId, @NewVoterNumber, @NewVoterNumber, @ActionType, @UserId, @DeviceId, 'SUCCESS', GETUTCDATE());
                END

                END CONVERSATION @ConversationHandle;
                COMMIT TRANSACTION;
            END TRY
            BEGIN CATCH
                DECLARE @ErrMessage NVARCHAR(MAX) = ERROR_MESSAGE();
                DECLARE @ErrNum INT = ERROR_NUMBER();

                IF (XACT_STATE() <> 0)
                    ROLLBACK TRANSACTION;

                BEGIN TRY
                    INSERT INTO [dbo].[tblSyncInsertErrors]
                        ([ConversationHandle], [MessageTypeName], [MessageBody], [ErrorMessage], [ErrorNumber])
                    VALUES
                        (@ConversationHandle, @MessageTypeName, CAST(@MessageBody AS NVARCHAR(MAX)), @ErrMessage, @ErrNum);

                    UPDATE [dbo].[tblSyncLog]
                    SET [Status] = 'FAILED',
                        [ErrorMessage] = @ErrMessage
                    WHERE [UploadId] = @UploadId;
                END TRY
                BEGIN CATCH
                END CATCH
            END CATCH
        END
        ELSE
        BEGIN
            END CONVERSATION @ConversationHandle;
            COMMIT TRANSACTION;
        END
    END
END;
GO

-- 3. Re-enable Queue Activation
ALTER QUEUE [dbo].[SyncInsertQueue]
WITH STATUS = ON,
     ACTIVATION (
         STATUS = ON,
         PROCEDURE_NAME = [dbo].[sp_ProcessSyncInsert],
         MAX_QUEUE_READERS = 1,
         EXECUTE AS OWNER
     );
GO

-- 4. Update sp_Sync_New to receive all demographic parameters and pack into XML
IF OBJECT_ID('dbo.sp_Sync_New', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_Sync_New;
GO

SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE PROCEDURE dbo.sp_Sync_New
    @UploadId NVARCHAR(100),
    @FName NVARCHAR(100),
    @LName NVARCHAR(100),
    @LocationId INT = NULL,
    @WardId INT = NULL,
    @DOB DATETIME = NULL,
    @Gender NVARCHAR(10) = NULL,
    @UserId INT = NULL,
    @DeviceId NVARCHAR(100) = NULL,
    @SevisPassId NVARCHAR(50) = NULL,
    @SevisPassStatus NVARCHAR(50) = NULL,
    @FatherFName NVARCHAR(100) = NULL,
    @FatherLName NVARCHAR(100) = NULL,
    @MotherFName NVARCHAR(100) = NULL,
    @MotherLName NVARCHAR(100) = NULL,
    @ProvOfBirthFK INT = NULL,
    @PlaceOfBirth NVARCHAR(100) = NULL,
    @OccupationFK INT = NULL,
    @ClanFK INT = NULL,
    @Clan NVARCHAR(100) = NULL,
    @SubClan NVARCHAR(100) = NULL,
    @Address NVARCHAR(250) = NULL,
    @NatID NVARCHAR(100) = NULL,
    @NatIDRecordNo NVARCHAR(100) = NULL,
    @HouseFK INT = NULL,
    @HouseSortOrder INT = NULL,
    @FamilyFK INT = NULL,
    @FamilySortOrder INT = NULL,
    @FamilyNumber NVARCHAR(100) = NULL,
    @FamilyName NVARCHAR(100) = NULL,
    @OpenElectorate NVARCHAR(100) = NULL,
    @RestHouse NVARCHAR(100) = NULL,
    @SectionNo NVARCHAR(50) = NULL,
    @LotNo NVARCHAR(50) = NULL,
    @StreetName NVARCHAR(100) = NULL,
    @SuburbTownSettlement NVARCHAR(100) = NULL,
    @Comment NVARCHAR(MAX) = NULL,
    @Lat DECIMAL(18,6) = NULL,
    @Long DECIMAL(18,6) = NULL,
    @Religion NVARCHAR(100) = NULL,
    @ClanId INT = NULL,
    @EnrolmentFormNumber NVARCHAR(100) = NULL,
    @EnrolmentFormType NVARCHAR(100) = NULL,
    @TempElectorId INT = NULL,
    @isYOB BIT = NULL,
    @isPWD BIT = NULL,
    @dpo NVARCHAR(100) = NULL,
    @ElectorProfileImage NVARCHAR(250) = NULL,
    @ElectorFormImage NVARCHAR(250) = NULL,
    @MKALocationId INT = NULL,
    @MKAWardId INT = NULL,
    @MKALLGId INT = NULL,
    @MKADistrictId INT = NULL,
    @MKAClanId INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- A. Idempotency Check
    DECLARE @ExistingRecordNo BIGINT, @ExistingElectorId BIGINT, @ExistingStatus NVARCHAR(50);
    SELECT TOP 1 
        @ExistingRecordNo = RecordNo, 
        @ExistingElectorId = ElectorId, 
        @ExistingStatus = Status
    FROM dbo.tblSyncLog 
    WHERE UploadId = @UploadId;

    IF (@ExistingStatus = 'SUCCESS')
    BEGIN
        SELECT 1 AS IsSuccess, @ExistingElectorId AS ElectorId, @ExistingRecordNo AS RecordNo, 'ALREADY_PROCESSED' AS Message;
        RETURN;
    END

    -- B. Send Message to Service Broker Queue for atomic serialized processing
    BEGIN TRY
        DECLARE @InitConversation UNIQUEIDENTIFIER;
        DECLARE @Msg XML;

        SET @Msg = (
            SELECT 
                @UploadId AS UploadId,
                @FName AS FName,
                @LName AS LName,
                @LocationId AS LocationId,
                @WardId AS WardId,
                @DOB AS DOB,
                @Gender AS Gender,
                'NEW' AS ActionType,
                @UserId AS UserId,
                @DeviceId AS DeviceId,
                @SevisPassId AS SevisPassId,
                @SevisPassStatus AS SevisPassStatus,
                @FatherFName AS FatherFName,
                @FatherLName AS FatherLName,
                @MotherFName AS MotherFName,
                @MotherLName AS MotherLName,
                @ProvOfBirthFK AS ProvOfBirthFK,
                @PlaceOfBirth AS PlaceOfBirth,
                @OccupationFK AS OccupationFK,
                @ClanFK AS ClanFK,
                @Clan AS Clan,
                @SubClan AS SubClan,
                @Address AS Address,
                @NatID AS NatID,
                @NatIDRecordNo AS NatIDRecordNo,
                @HouseFK AS HouseFK,
                @HouseSortOrder AS HouseSortOrder,
                @FamilyFK AS FamilyFK,
                @FamilySortOrder AS FamilySortOrder,
                @FamilyNumber AS FamilyNumber,
                @FamilyName AS FamilyName,
                @OpenElectorate AS OpenElectorate,
                @RestHouse AS RestHouse,
                @SectionNo AS SectionNo,
                @LotNo AS LotNo,
                @StreetName AS StreetName,
                @SuburbTownSettlement AS SuburbTownSettlement,
                @Comment AS Comment,
                @Lat AS Lat,
                @Long AS Long,
                @Religion AS Religion,
                @ClanId AS ClanId,
                @EnrolmentFormNumber AS EnrolmentFormNumber,
                @EnrolmentFormType AS EnrolmentFormType,
                @TempElectorId AS TempElectorId,
                @isYOB AS isYOB,
                @isPWD AS isPWD,
                @dpo AS dpo,
                @ElectorProfileImage AS ElectorProfileImage,
                @ElectorFormImage AS ElectorFormImage,
                @MKALocationId AS MKALocationId,
                @MKAWardId AS MKAWardId,
                @MKALLGId AS MKALLGId,
                @MKADistrictId AS MKADistrictId,
                @MKAClanId AS MKAClanId
            FOR XML PATH('Voter')
        );

        BEGIN DIALOG CONVERSATION @InitConversation
            FROM SERVICE [SyncInsertService]
            TO SERVICE 'SyncInsertService'
            ON CONTRACT [//PNGEC/Sync/InsertContract]
            WITH ENCRYPTION = OFF;

        SEND ON CONVERSATION @InitConversation
            MESSAGE TYPE [//PNGEC/Sync/InsertMessage] (@Msg);

        -- Record initial state in tblSyncLog
        IF NOT EXISTS (SELECT 1 FROM dbo.tblSyncLog WHERE UploadId = @UploadId)
        BEGIN
            INSERT INTO dbo.tblSyncLog (UploadId, ActionType, UserId, DeviceId, Status, CreatedDate)
            VALUES (@UploadId, 'NEW', @UserId, @DeviceId, 'PENDING_QUEUE', GETUTCDATE());
        END

        SELECT 1 AS IsSuccess, 0 AS ElectorId, 0 AS RecordNo, 'QUEUED' AS Message;
    END TRY
    BEGIN CATCH
        DECLARE @ErrMsg NVARCHAR(MAX) = ERROR_MESSAGE();
        SELECT 0 AS IsSuccess, -1 AS ElectorId, 0 AS RecordNo, @ErrMsg AS Message;
    END CATCH
END;
GO

-- 5. Update sp_Sync_Update to update staging tblroll with full fields
IF OBJECT_ID('dbo.sp_Sync_Update', 'P') IS NOT NULL
    DROP PROCEDURE dbo.sp_Sync_Update;
GO

SET ANSI_NULLS ON;
GO
SET QUOTED_IDENTIFIER ON;
GO

CREATE PROCEDURE dbo.sp_Sync_Update
    @UploadId NVARCHAR(100),
    @ElectorId BIGINT,
    @FName NVARCHAR(100) = NULL,
    @LName NVARCHAR(100) = NULL,
    @DOB DATETIME = NULL,
    @Gender NVARCHAR(10) = NULL,
    @LocationId INT = NULL,
    @UserId INT = NULL,
    @DeviceId NVARCHAR(100) = NULL,
    @SevisPassId NVARCHAR(50) = NULL,
    @SevisPassStatus NVARCHAR(50) = NULL,
    @FatherFName NVARCHAR(100) = NULL,
    @FatherLName NVARCHAR(100) = NULL,
    @MotherFName NVARCHAR(100) = NULL,
    @MotherLName NVARCHAR(100) = NULL,
    @ProvOfBirthFK INT = NULL,
    @PlaceOfBirth NVARCHAR(100) = NULL,
    @OccupationFK INT = NULL,
    @ClanFK INT = NULL,
    @Clan NVARCHAR(100) = NULL,
    @SubClan NVARCHAR(100) = NULL,
    @Address NVARCHAR(250) = NULL,
    @NatID NVARCHAR(100) = NULL,
    @NatIDRecordNo NVARCHAR(100) = NULL,
    @HouseFK INT = NULL,
    @HouseSortOrder INT = NULL,
    @FamilyFK INT = NULL,
    @FamilySortOrder INT = NULL,
    @FamilyNumber NVARCHAR(100) = NULL,
    @FamilyName NVARCHAR(100) = NULL,
    @OpenElectorate NVARCHAR(100) = NULL,
    @RestHouse NVARCHAR(100) = NULL,
    @SectionNo NVARCHAR(50) = NULL,
    @LotNo NVARCHAR(50) = NULL,
    @StreetName NVARCHAR(100) = NULL,
    @SuburbTownSettlement NVARCHAR(100) = NULL,
    @Comment NVARCHAR(MAX) = NULL,
    @Lat DECIMAL(18,6) = NULL,
    @Long DECIMAL(18,6) = NULL,
    @Religion NVARCHAR(100) = NULL,
    @ClanId INT = NULL,
    @EnrolmentFormNumber NVARCHAR(100) = NULL,
    @EnrolmentFormType NVARCHAR(100) = NULL,
    @TempElectorId INT = NULL,
    @isYOB BIT = NULL,
    @isPWD BIT = NULL,
    @dpo NVARCHAR(100) = NULL,
    @ElectorProfileImage NVARCHAR(250) = NULL,
    @ElectorFormImage NVARCHAR(250) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- A. Idempotency Check
    IF EXISTS (SELECT 1 FROM dbo.tblSyncLog WHERE UploadId = @UploadId AND Status = 'SUCCESS')
    BEGIN
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'ALREADY_PROCESSED' AS Message;
        RETURN;
    END

    BEGIN TRY
        BEGIN TRANSACTION;

        IF NOT EXISTS (SELECT 1 FROM [pngec-staging].[dbo].[tblroll] WHERE ElectorId = @ElectorId)
        BEGIN
            ROLLBACK TRANSACTION;
            SELECT 0 AS IsSuccess, -3 AS ElectorId, 'Elector not found in staging' AS Message;
            RETURN;
        END

        UPDATE [pngec-staging].[dbo].[tblroll]
        SET
            FName = ISNULL(@FName, FName),
            LName = ISNULL(@LName, LName),
            DOB = ISNULL(@DOB, DOB),
            Gender = CASE WHEN @Gender IS NOT NULL THEN (CASE WHEN UPPER(LEFT(LTRIM(@Gender), 1)) = 'F' THEN 'F' ELSE 'M' END) ELSE Gender END,
            LocationId = ISNULL(@LocationId, LocationId),
            ModifiedBy = @UserId,
            ModifiedDate = GETDATE(),
            SevisPassId = ISNULL(@SevisPassId, SevisPassId),
            SevisPassStatus = ISNULL(@SevisPassStatus, SevisPassStatus),
            FatherFName = ISNULL(@FatherFName, FatherFName),
            FatherLName = ISNULL(@FatherLName, FatherLName),
            MotherFName = ISNULL(@MotherFName, MotherFName),
            MotherLName = ISNULL(@MotherLName, MotherLName),
            ProvOfBirthFK = ISNULL(@ProvOfBirthFK, ProvOfBirthFK),
            PlaceOfBirth = ISNULL(@PlaceOfBirth, PlaceOfBirth),
            OccupationFK = ISNULL(@OccupationFK, OccupationFK),
            ClanFK = ISNULL(@ClanFK, ClanFK),
            Clan = ISNULL(@Clan, Clan),
            SubClan = ISNULL(@SubClan, SubClan),
            Address = ISNULL(@Address, Address),
            NatID = ISNULL(@NatID, NatID),
            NatIDRecordNo = ISNULL(@NatIDRecordNo, NatIDRecordNo),
            HouseFK = ISNULL(@HouseFK, HouseFK),
            HouseSortOrder = ISNULL(@HouseSortOrder, HouseSortOrder),
            FamilyFK = ISNULL(@FamilyFK, FamilyFK),
            FamilySortOrder = ISNULL(@FamilySortOrder, FamilySortOrder),
            FamilyNumber = ISNULL(@FamilyNumber, FamilyNumber),
            FamilyName = ISNULL(@FamilyName, FamilyName),
            OpenElectorate = ISNULL(@OpenElectorate, OpenElectorate),
            RestHouse = ISNULL(@RestHouse, RestHouse),
            SectionNo = ISNULL(@SectionNo, SectionNo),
            LotNo = ISNULL(@LotNo, LotNo),
            StreetName = ISNULL(@StreetName, StreetName),
            SuburbTownSettlement = ISNULL(@SuburbTownSettlement, SuburbTownSettlement),
            Comment = ISNULL(@Comment, Comment),
            Lat = ISNULL(@Lat, Lat),
            Long = ISNULL(@Long, Long),
            Religion = ISNULL(@Religion, Religion),
            ClanId = ISNULL(@ClanId, ClanId),
            EnrolmentFormNumber = ISNULL(@EnrolmentFormNumber, EnrolmentFormNumber),
            EnrolmentFormType = ISNULL(@EnrolmentFormType, EnrolmentFormType),
            TempElectorId = ISNULL(@TempElectorId, TempElectorId),
            isYOB = ISNULL(@isYOB, isYOB),
            isPWD = ISNULL(@isPWD, isPWD),
            dpo = ISNULL(@dpo, dpo),
            ElectorProfileImage = ISNULL(@ElectorProfileImage, ElectorProfileImage),
            ElectorFormImage = ISNULL(@ElectorFormImage, ElectorFormImage)
        WHERE ElectorId = @ElectorId;

        INSERT INTO dbo.tblSyncLog (UploadId, ElectorId, ActionType, UserId, DeviceId, Status, CreatedDate)
        VALUES (@UploadId, @ElectorId, 'UPDATE', @UserId, @DeviceId, 'SUCCESS', GETUTCDATE());

        COMMIT TRANSACTION;
        SELECT 1 AS IsSuccess, @ElectorId AS ElectorId, 'SUCCESS' AS Message;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        SELECT 0 AS IsSuccess, -5 AS ElectorId, ERROR_MESSAGE() AS Message;
    END CATCH
END;
GO


GO

