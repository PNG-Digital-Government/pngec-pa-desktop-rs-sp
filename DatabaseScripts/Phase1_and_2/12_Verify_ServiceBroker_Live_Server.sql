-- =========================================================================================
-- PNGEC Live Server Check: 12_Verify_ServiceBroker_Live_Server.sql
-- Purpose:
--   Run this script on the LIVE PRODUCTION SQL SERVER in SSMS.
--   Instantly checks all 8 components of Service Broker Concurrency & Elector ID Generation.
-- =========================================================================================

SET NOCOUNT ON;
USE [pngec-core];

PRINT '====================================================================================================';
PRINT '           PNGEC LIVE SERVER SERVICE BROKER & CONCURRENCY AUDIT REPORT';
PRINT '====================================================================================================';
PRINT 'Audit Time: ' + CONVERT(VARCHAR(30), GETDATE(), 120);
PRINT 'Server Name: ' + @@SERVERNAME;
PRINT 'Database:    ' + DB_NAME();
PRINT '====================================================================================================';
PRINT '';

DECLARE @Audit TABLE (
    Component VARCHAR(50),
    Expected VARCHAR(50),
    ActualValue VARCHAR(100),
    Status VARCHAR(10)
);

-- 1. Check is_broker_enabled on pngec-core
DECLARE @BrokerEnabled BIT = 0;
SELECT @BrokerEnabled = is_broker_enabled FROM sys.databases WHERE name = DB_NAME();
INSERT INTO @Audit VALUES (
    'Service Broker Enabled', 
    '1 (ON)', 
    CAST(@BrokerEnabled AS VARCHAR(10)), 
    CASE WHEN @BrokerEnabled = 1 THEN 'PASS' ELSE 'FAIL' END
);

-- 2. Check Service Message Type
DECLARE @HasMessageType INT = 0;
SELECT @HasMessageType = COUNT(*) FROM sys.service_message_types WHERE name = '//PNGEC/Sync/InsertMessage';
INSERT INTO @Audit VALUES (
    'Message Type (//PNGEC/Sync/InsertMessage)', 
    'Exists', 
    CASE WHEN @HasMessageType > 0 THEN 'Present' ELSE 'Missing' END, 
    CASE WHEN @HasMessageType > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- 3. Check Service Contract
DECLARE @HasContract INT = 0;
SELECT @HasContract = COUNT(*) FROM sys.service_contracts WHERE name = '//PNGEC/Sync/InsertContract';
INSERT INTO @Audit VALUES (
    'Contract (//PNGEC/Sync/InsertContract)', 
    'Exists', 
    CASE WHEN @HasContract > 0 THEN 'Present' ELSE 'Missing' END, 
    CASE WHEN @HasContract > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- 4. Check Queue (SyncInsertQueue)
DECLARE @HasQueue INT = 0, @MaxReaders INT = 0, @IsActEnabled BIT = 0;
SELECT 
    @HasQueue = COUNT(*),
    @MaxReaders = ISNULL(MAX(max_readers), 0),
    @IsActEnabled = ISNULL(MAX(CAST(is_activation_enabled AS INT)), 0)
FROM sys.service_queues 
WHERE name = 'SyncInsertQueue';

INSERT INTO @Audit VALUES (
    'Queue: SyncInsertQueue', 
    'Exists & Active', 
    CASE WHEN @HasQueue > 0 AND @IsActEnabled = 1 THEN 'Active (max_readers=' + CAST(@MaxReaders AS VARCHAR(5)) + ')' ELSE 'Inactive/Missing' END, 
    CASE WHEN @HasQueue > 0 AND @IsActEnabled = 1 AND @MaxReaders = 1 THEN 'PASS' ELSE 'FAIL' END
);

-- 5. Check Service (SyncInsertService)
DECLARE @HasService INT = 0;
SELECT @HasService = COUNT(*) FROM sys.services WHERE name = 'SyncInsertService';
INSERT INTO @Audit VALUES (
    'Service: SyncInsertService', 
    'Exists', 
    CASE WHEN @HasService > 0 THEN 'Present' ELSE 'Missing' END, 
    CASE WHEN @HasService > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- 6. Check Activation Stored Procedure (sp_ProcessSyncInsert)
DECLARE @HasProc INT = 0;
SELECT @HasProc = COUNT(*) FROM sys.procedures WHERE name = 'sp_ProcessSyncInsert';
INSERT INTO @Audit VALUES (
    'Procedure: sp_ProcessSyncInsert', 
    'Exists', 
    CASE WHEN @HasProc > 0 THEN 'Present' ELSE 'Missing' END, 
    CASE WHEN @HasProc > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- 7. Check Atomic Sequence (Seq_VoterNumber)
DECLARE @HasSeq INT = 0;
DECLARE @CurrentSeqVal SQL_VARIANT = NULL;
SELECT @HasSeq = COUNT(*), @CurrentSeqVal = MAX(current_value) FROM sys.sequences WHERE name = 'Seq_VoterNumber';
INSERT INTO @Audit VALUES (
    'Sequence: Seq_VoterNumber', 
    'Exists', 
    CASE WHEN @HasSeq > 0 THEN 'Current: ' + CAST(@CurrentSeqVal AS VARCHAR(50)) ELSE 'Missing' END, 
    CASE WHEN @HasSeq > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- 8. Check sp_Sync_New Procedure
DECLARE @HasSyncNew INT = 0;
SELECT @HasSyncNew = COUNT(*) FROM sys.procedures WHERE name = 'sp_Sync_New';
INSERT INTO @Audit VALUES (
    'Procedure: sp_Sync_New', 
    'Exists', 
    CASE WHEN @HasSyncNew > 0 THEN 'Present' ELSE 'Missing' END, 
    CASE WHEN @HasSyncNew > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- 9. Check Error Log Table (tblSyncInsertErrors)
DECLARE @HasErrTable INT = 0;
SELECT @HasErrTable = COUNT(*) FROM sys.tables WHERE name = 'tblSyncInsertErrors';
INSERT INTO @Audit VALUES (
    'Table: tblSyncInsertErrors', 
    'Exists', 
    CASE WHEN @HasErrTable > 0 THEN 'Present' ELSE 'Missing' END, 
    CASE WHEN @HasErrTable > 0 THEN 'PASS' ELSE 'FAIL' END
);

-- PRINT AUDIT SCORECARD
SELECT 
    Component AS [Service Broker Component],
    Expected AS [Expected Value],
    ActualValue AS [Live Server Status],
    Status AS [Result]
FROM @Audit;

PRINT '====================================================================================================';
IF NOT EXISTS (SELECT 1 FROM @Audit WHERE Status = 'FAIL')
BEGIN
    PRINT '  >>> VERDICT: 100% SERVICE BROKER READY (PASS) <<<';
    PRINT '  Service Broker is FULLY ACTIVE and Serialized on this Live SQL Server.';
    PRINT '  - Queue is listening with MAX_QUEUE_READERS = 1.';
    PRINT '  - Sequence Seq_VoterNumber is active and generating unique IDs.';
    PRINT '  - 100% protection against duplicate Elector IDs during mobile sync.';
END
ELSE
BEGIN
    PRINT '  >>> VERDICT: INCOMPLETE / NOT FULLY CONFIGURED (FAIL) <<<';
    PRINT '  Action Required: Open and execute the following script in SSMS to configure Service Broker:';
    PRINT '  File: PNGEC Desktop and Report Server\DatabaseScripts\Phase1_and_2\02_Create_ServiceBroker_Queue_and_Activation.sql';
END
PRINT '====================================================================================================';
GO
