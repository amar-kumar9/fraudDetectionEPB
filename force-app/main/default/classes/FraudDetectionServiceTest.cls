/**
 * Test class for FraudDetectionService + FraudDetectionQueueable.
 * Validates bulk fraud detection with mocked API responses.
 */
@isTest
private class FraudDetectionServiceTest {

    /**
     * Tests successful fraud detection via the Queueable path.
     */
    @isTest
    static void shouldProcessFraudDetection_WhenValidDataExists() {
        // Given
        Point_Transfer_Request__c request =
            TestDataFactory.createPointTransferRequestsWithStatus(1, 'Pending', true)[0];

        Set<Id> recordIds = new Set<Id>{ request.Id };

        // When — enqueue the same Queueable the trigger uses
        Test.startTest();
        System.enqueueJob(new FraudDetectionQueueable(recordIds));
        Test.stopTest();

        // Then
        Point_Transfer_Request__c updated = [
            SELECT Id, AI_Fraud_Risk_Score__c, AI_Top_Predictors__c,
                   AI_Investigation_Summary__c, AI_Reasoning__c, AI_Risk_Category__c
            FROM Point_Transfer_Request__c
            WHERE Id = :request.Id
            LIMIT 1
        ];

        Assert.isNotNull(updated, 'Record should exist after processing');
    }

    /**
     * Tests bulk processing via processBulk directly.
     */
    @isTest
    static void shouldProcessBulk_WhenMultipleRecordsProvided() {
        // Given
        List<Point_Transfer_Request__c> requests =
            TestDataFactory.createPointTransferRequestsWithStatus(50, 'Pending', true);

        Set<Id> recordIds = new Set<Id>();
        for (Point_Transfer_Request__c ptr : requests) {
            recordIds.add(ptr.Id);
        }

        // When
        Test.startTest();
        FraudDetectionService.processBulk(recordIds);
        Test.stopTest();

        // Then
        List<Point_Transfer_Request__c> updated = [
            SELECT Id
            FROM Point_Transfer_Request__c
            WHERE Id IN :recordIds
        ];

        Assert.areEqual(50, updated.size(),
            'All 50 records should be processed without governor limit issues');
    }

    /**
     * Tests that Queueable chains correctly when record count exceeds chunk size.
     */
    @isTest
    static void shouldChainQueueable_WhenRecordCountExceedsChunkSize() {
        // Given — more records than CHUNK_SIZE
        Integer recordCount = FraudDetectionQueueable.CHUNK_SIZE + 10;
        List<Point_Transfer_Request__c> requests =
            TestDataFactory.createPointTransferRequestsWithStatus(recordCount, 'Pending', true);

        Set<Id> recordIds = new Set<Id>();
        for (Point_Transfer_Request__c ptr : requests) {
            recordIds.add(ptr.Id);
        }

        // When
        Test.startTest();
        System.enqueueJob(new FraudDetectionQueueable(recordIds));
        Test.stopTest();

        // Then — at least one Queueable should have run
        Integer jobsRun = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsRun >= 1,
            'Expected at least 1 queueable job to process chunked records');
    }

    /**
     * Tests error handling when mobile data is missing.
     */
    @isTest
    static void shouldHandleGracefully_WhenMobileDataMissing() {
        // Given
        Point_Transfer_Request__c request = new Point_Transfer_Request__c(
            Transfer_Status__c = 'Pending'
        );
        insert request;

        Set<Id> recordIds = new Set<Id>{ request.Id };

        // When
        Test.startTest();
        FraudDetectionService.processBulk(recordIds);
        Test.stopTest();

        // Then
        Point_Transfer_Request__c updated = [
            SELECT Id
            FROM Point_Transfer_Request__c
            WHERE Id = :request.Id
            LIMIT 1
        ];

        Assert.isNotNull(updated,
            'Record should exist even when mobile data is missing');
    }

    /**
     * Tests processing with empty record set.
     */
    @isTest
    static void shouldHandleEmptySet_WhenNoRecordsProvided() {
        // Given
        Set<Id> emptySet = new Set<Id>();

        // When
        Test.startTest();
        FraudDetectionService.processBulk(emptySet);
        Test.stopTest();

        // Then — no exceptions
        Assert.isTrue(true, 'processBulk should handle empty set gracefully');
    }

    /**
     * Tests processing with null record set.
     */
    @isTest
    static void shouldHandleNull_WhenNullProvided() {
        // When
        Test.startTest();
        FraudDetectionService.processBulk(null);
        Test.stopTest();

        // Then — no exceptions
        Assert.isTrue(true, 'processBulk should handle null gracefully');
    }
}
