USE [pngec-final];
GO

-- 1. Add all missing columns to [pngec-final].[dbo].[tblroll]
IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'EnrolmentFormType')
    ALTER TABLE dbo.tblroll ADD EnrolmentFormType INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'EnrolmentFormNumber')
    ALTER TABLE dbo.tblroll ADD EnrolmentFormNumber VARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'DuplicateId')
    ALTER TABLE dbo.tblroll ADD DuplicateId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'AuditDescription')
    ALTER TABLE dbo.tblroll ADD AuditDescription VARCHAR(500) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'HasTransferInForm11')
    ALTER TABLE dbo.tblroll ADD HasTransferInForm11 BIT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInRegionId')
    ALTER TABLE dbo.tblroll ADD TransferInRegionId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInProvinceId')
    ALTER TABLE dbo.tblroll ADD TransferInProvinceId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInDistrictId')
    ALTER TABLE dbo.tblroll ADD TransferInDistrictId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInLLGId')
    ALTER TABLE dbo.tblroll ADD TransferInLLGId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInWardId')
    ALTER TABLE dbo.tblroll ADD TransferInWardId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInLocationId')
    ALTER TABLE dbo.tblroll ADD TransferInLocationId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutRegionId')
    ALTER TABLE dbo.tblroll ADD TransferOutRegionId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutProvinceId')
    ALTER TABLE dbo.tblroll ADD TransferOutProvinceId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutDistrictId')
    ALTER TABLE dbo.tblroll ADD TransferOutDistrictId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutLLGId')
    ALTER TABLE dbo.tblroll ADD TransferOutLLGId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutWardId')
    ALTER TABLE dbo.tblroll ADD TransferOutWardId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutLocationId')
    ALTER TABLE dbo.tblroll ADD TransferOutLocationId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInMKADistrictId')
    ALTER TABLE dbo.tblroll ADD TransferInMKADistrictId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInMKALLGId')
    ALTER TABLE dbo.tblroll ADD TransferInMKALLGId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInMKAWardId')
    ALTER TABLE dbo.tblroll ADD TransferInMKAWardId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferInMKALocationId')
    ALTER TABLE dbo.tblroll ADD TransferInMKALocationId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutMKADistrictId')
    ALTER TABLE dbo.tblroll ADD TransferOutMKADistrictId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutMKALLGId')
    ALTER TABLE dbo.tblroll ADD TransferOutMKALLGId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutMKAWardId')
    ALTER TABLE dbo.tblroll ADD TransferOutMKAWardId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'TransferOutMKALocationId')
    ALTER TABLE dbo.tblroll ADD TransferOutMKALocationId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'Religion')
    ALTER TABLE dbo.tblroll ADD Religion NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'OldElectorID')
    ALTER TABLE dbo.tblroll ADD OldElectorID BIGINT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'FamilyNumber')
    ALTER TABLE dbo.tblroll ADD FamilyNumber NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'FamilyName')
    ALTER TABLE dbo.tblroll ADD FamilyName NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'OpenElectorate')
    ALTER TABLE dbo.tblroll ADD OpenElectorate NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'RestHouse')
    ALTER TABLE dbo.tblroll ADD RestHouse NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SectionNo')
    ALTER TABLE dbo.tblroll ADD SectionNo NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'LotNo')
    ALTER TABLE dbo.tblroll ADD LotNo NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'StreetName')
    ALTER TABLE dbo.tblroll ADD StreetName NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SuburbTownSettlement')
    ALTER TABLE dbo.tblroll ADD SuburbTownSettlement NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'MKALocationId')
    ALTER TABLE dbo.tblroll ADD MKALocationId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'MKAWardId')
    ALTER TABLE dbo.tblroll ADD MKAWardId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'MKALLGId')
    ALTER TABLE dbo.tblroll ADD MKALLGId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'MKADistrictId')
    ALTER TABLE dbo.tblroll ADD MKADistrictId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'MKAClanId')
    ALTER TABLE dbo.tblroll ADD MKAClanId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'ClanId')
    ALTER TABLE dbo.tblroll ADD ClanId INT NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SevisPassId')
    ALTER TABLE dbo.tblroll ADD SevisPassId NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SevisPassStatus')
    ALTER TABLE dbo.tblroll ADD SevisPassStatus NVARCHAR(100) NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SevisPassVerifiedDate')
    ALTER TABLE dbo.tblroll ADD SevisPassVerifiedDate DATETIME NULL;

IF NOT EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.tblroll') AND name = 'SevisPassDiscrepancy')
    ALTER TABLE dbo.tblroll ADD SevisPassDiscrepancy NVARCHAR(500) NULL;

PRINT 'Added all missing columns to [pngec-final].[dbo].[tblroll]!';
GO
