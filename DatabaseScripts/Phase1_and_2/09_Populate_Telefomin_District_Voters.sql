-- =========================================================================================
-- PNGEC Phase 1 & 2: 09_Populate_Telefomin_District_Voters.sql
-- Purpose: Populate Electoral Roll Records for Telefomin District (West Sepik)
--          Targeting Ward 9 (MISINMIN - WardId: 8692) & Ward 2 (ATEMTKIAKMIN - WardId: 2943)
--          in LLG: TELEFOMIN URBAN (LLGId: 658), District: TELEFOMIN (DistrictId: 81)
-- =========================================================================================

SET NOCOUNT ON;
GO

-- 1. Ensure records in [pngec-final].[dbo].[tblroll]
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = 'pngec-final')
BEGIN
    USE [pngec-final];

    PRINT '--> Seeding voters for Telefomin District in [pngec-final]...';

    -- Cleanup existing test records for Telefomin to prevent duplicates
    DELETE FROM dbo.tblroll 
    WHERE DistrictId = 81 AND WardId IN (8692, 2943) AND ElectorId BETWEEN 81000001 AND 81000200;

    -- Seeding Ward 9: MISINMIN (WardId: 8692)
    INSERT INTO dbo.tblroll 
    (
        [ElectorId], [RecordNo], [OldElectorID], [UploadId], [FName], [LName], [VoterName],
        [LocationId], [WardId], [LLGId], [DistrictId], [ProvinceId], [RegionId],
        [DOB], [Gender], [Status], [CreatedBy], [CreatedDate], [IsApproved], [IsRejected],
        [Clan], [SubClan], [Address], [Religion], [OccupationFK], [ClanFK],
        [MKALocationId], [MKAWardId], [MKALLGId], [MKADistrictId]
    )
    VALUES
    -- MISINMIN Ward 9 Voters
    (81000001, 81000001, 71000001, 'UPLOAD_TF_001', 'Leonard', 'Wanusim', 'Leonard Wanusim', 0, 8692, 658, 81, 18, 3, '1985-04-12', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Min Clan', 'Telefomin', 'Misinmin Village Ward 9', 'Christian', 1, 1, 0, 8692, 658, 81),
    (81000002, 81000002, 71000002, 'UPLOAD_TF_002', 'Grace', 'Wanusim', 'Grace Wanusim', 0, 8692, 658, 81, 18, 3, '1988-08-25', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Min Clan', 'Telefomin', 'Misinmin Village Ward 9', 'Christian', 2, 1, 0, 8692, 658, 81),
    (81000003, 81000003, 71000003, 'UPLOAD_TF_003', 'John', 'Sepik', 'John Sepik', 0, 8692, 658, 81, 18, 3, '1976-02-14', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Urapmin', 'Sepik River', 'Misinmin Section 1', 'Catholic', 3, 2, 0, 8692, 658, 81),
    (81000004, 81000004, 71000004, 'UPLOAD_TF_004', 'Mary', 'Sepik', 'Mary Sepik', 0, 8692, 658, 81, 18, 3, '1980-11-30', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Urapmin', 'Sepik River', 'Misinmin Section 1', 'Catholic', 4, 2, 0, 8692, 658, 81),
    (81000005, 81000005, 71000005, 'UPLOAD_TF_005', 'Samuel', 'Tifalmin', 'Samuel Tifalmin', 0, 8692, 658, 81, 18, 3, '1992-06-18', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Tifalmin', 'Upper Min', 'Misinmin Valley', 'Baptist', 5, 3, 0, 8692, 658, 81),
    (81000006, 81000006, 71000006, 'UPLOAD_TF_006', 'Ruth', 'Tifalmin', 'Ruth Tifalmin', 0, 8692, 658, 81, 18, 3, '1995-09-05', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Tifalmin', 'Upper Min', 'Misinmin Valley', 'Baptist', 6, 3, 0, 8692, 658, 81),
    (81000007, 81000007, 71000007, 'UPLOAD_TF_007', 'Peter', 'Oksapmin', 'Peter Oksapmin', 0, 8692, 658, 81, 18, 3, '1968-12-01', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Oksapmin', 'Highland Min', 'Misinmin Hill', 'SDA', 1, 4, 0, 8692, 658, 81),
    (81000008, 81000008, 71000008, 'UPLOAD_TF_008', 'Sarah', 'Oksapmin', 'Sarah Oksapmin', 0, 8692, 658, 81, 18, 3, '1972-03-22', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Oksapmin', 'Highland Min', 'Misinmin Hill', 'SDA', 2, 4, 0, 8692, 658, 81),
    (81000009, 81000009, 71000009, 'UPLOAD_TF_009', 'David', 'Eliptamin', 'David Eliptamin', 0, 8692, 658, 81, 18, 3, '1983-07-19', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Eliptamin', 'Valley Min', 'Misinmin Centre', 'Lutheran', 3, 5, 0, 8692, 658, 81),
    (81000010, 81000010, 71000010, 'UPLOAD_TF_010', 'Esther', 'Eliptamin', 'Esther Eliptamin', 0, 8692, 658, 81, 18, 3, '1987-10-11', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Eliptamin', 'Valley Min', 'Misinmin Centre', 'Lutheran', 4, 5, 0, 8692, 658, 81),
    (81000011, 81000011, 71000011, 'UPLOAD_TF_011', 'Paul', 'Falamin', 'Paul Falamin', 0, 8692, 658, 81, 18, 3, '1990-01-20', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Falamin', 'Min Basin', 'Misinmin Airstrip Rd', 'Christian', 5, 6, 0, 8692, 658, 81),
    (81000012, 81000012, 71000012, 'UPLOAD_TF_012', 'Rebecca', 'Falamin', 'Rebecca Falamin', 0, 8692, 658, 81, 18, 3, '1993-05-15', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Falamin', 'Min Basin', 'Misinmin Airstrip Rd', 'Christian', 6, 6, 0, 8692, 658, 81),
    (81000013, 81000013, 71000013, 'UPLOAD_TF_013', 'Simon', 'Feramin', 'Simon Feramin', 0, 8692, 658, 81, 18, 3, '1979-09-09', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Feramin', 'Gorge Clan', 'Misinmin Block 2', 'Catholic', 1, 7, 0, 8692, 658, 81),
    (81000014, 81000014, 71000014, 'UPLOAD_TF_014', 'Naomi', 'Feramin', 'Naomi Feramin', 0, 8692, 658, 81, 18, 3, '1984-12-04', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Feramin', 'Gorge Clan', 'Misinmin Block 2', 'Catholic', 2, 7, 0, 8692, 658, 81),
    (81000015, 81000015, 71000015, 'UPLOAD_TF_015', 'Luke', 'Bimin', 'Luke Bimin', 0, 8692, 658, 81, 18, 3, '1991-08-17', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Bimin', 'Border Min', 'Misinmin Station', 'Baptist', 3, 8, 0, 8692, 658, 81),

    -- ATEMTKIAKMIN Ward 2 (WardId: 2943) Voters
    (81000101, 81000101, 71000101, 'UPLOAD_TF_101', 'Thomas', 'Atemtkiak', 'Thomas Atemtkiak', 0, 2943, 658, 81, 18, 3, '1982-03-10', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Atem Clan', 'Atemtkiakmin', 'Atemtkiakmin Ward 2', 'Christian', 1, 9, 0, 2943, 658, 81),
    (81000102, 81000102, 71000102, 'UPLOAD_TF_102', 'Elizabeth', 'Atemtkiak', 'Elizabeth Atemtkiak', 0, 2943, 658, 81, 18, 3, '1986-07-22', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Atem Clan', 'Atemtkiakmin', 'Atemtkiakmin Ward 2', 'Christian', 2, 9, 0, 2943, 658, 81),
    (81000103, 81000103, 71000103, 'UPLOAD_TF_103', 'James', 'Kuskusmin', 'James Kuskusmin', 0, 2943, 658, 81, 18, 3, '1978-11-15', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Kuskus', 'Urban Sector', 'Atemtkiakmin Village', 'Catholic', 3, 10, 0, 2943, 658, 81),
    (81000104, 81000104, 71000104, 'UPLOAD_TF_104', 'Dorothy', 'Kuskusmin', 'Dorothy Kuskusmin', 0, 2943, 658, 81, 18, 3, '1981-04-29', 'F', 'OLD', 1, GETDATE(), 1, 0, 'Kuskus', 'Urban Sector', 'Atemtkiakmin Village', 'Catholic', 4, 10, 0, 2943, 658, 81),
    (81000105, 81000105, 71000105, 'UPLOAD_TF_105', 'Andrew', 'Sominkap', 'Andrew Sominkap', 0, 2943, 658, 81, 18, 3, '1994-10-08', 'M', 'OLD', 1, GETDATE(), 1, 0, 'Somin', 'Ridge Clan', 'Atemtkiakmin North', 'Baptist', 5, 11, 0, 2943, 658, 81);

    PRINT '--> Successfully inserted ' + CAST(@@ROWCOUNT AS VARCHAR) + ' voters in [pngec-final].[dbo].[tblroll]!';
END
GO

-- 2. Also ensure records exist in [pngec-staging].[dbo].[tblroll]
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = 'pngec-staging')
BEGIN
    USE [pngec-staging];

    PRINT '--> Seeding voters for Telefomin District in [pngec-staging]...';

    DELETE FROM dbo.tblroll 
    WHERE DistrictId = 81 AND WardId IN (8692, 2943) AND ElectorId BETWEEN 81000001 AND 81000200;

    INSERT INTO dbo.tblroll 
    (
        [ElectorId], [RecordNo], [OldElectorID], [UploadId], [FName], [LName], [VoterName],
        [LocationId], [WardId], [LLGId], [DistrictId], [ProvinceId], [RegionId],
        [DOB], [Gender], [Status], [CreatedBy], [CreatedDate], [IsApproved], [IsRejected],
        [Clan], [SubClan], [Address], [Religion], [OccupationFK], [ClanFK],
        [MKALocationId], [MKAWardId], [MKALLGId], [MKADistrictId]
    )
    SELECT 
        [ElectorId], [RecordNo], [OldElectorID], [UploadId], [FName], [LName], [VoterName],
        [LocationId], [WardId], [LLGId], [DistrictId], [ProvinceId], [RegionId],
        [DOB], [Gender], [Status], [CreatedBy], [CreatedDate], [IsApproved], [IsRejected],
        [Clan], [SubClan], [Address], [Religion], [OccupationFK], [ClanFK],
        [MKALocationId], [MKAWardId], [MKALLGId], [MKADistrictId]
    FROM [pngec-final].dbo.tblroll
    WHERE DistrictId = 81 AND WardId IN (8692, 2943) AND ElectorId BETWEEN 81000001 AND 81000200;

    PRINT '--> Successfully mirrored Telefomin voters into [pngec-staging].[dbo].[tblroll]!';
END
GO

PRINT '=================================================================================';
PRINT '  TELEFOMIN ELECTORAL ROLL SEEDING COMPLETED SUCCESSFULLY                        ';
PRINT '  Wards Populated: 8692 (MISINMIN - Ward 9) and 2943 (ATEMTKIAKMIN - Ward 2)     ';
PRINT '=================================================================================';
GO
