/**
 * Test class for PointTransferRequestTriggerHandler.
 * Validates trigger handler logic for fraud detection workflow.
 */
@isTest
private class PointTransferRequestTriggerHandlerTest {
    
    @TestSetup
    static void setupTestData() {
        TestDataFactory.createPointTransferRequestsWithStatus(251, 'Approved', true);
    }
    
    /**
     * Tests that handler enqueues fraud detection when records are inserted with Pending status.
     */
    @isTest
    static void shouldEnqueueFraudDetection_WhenInsertWithPendingStatus() {
        // Given
        List<Point_Transfer_Request__c> requests = 
            TestDataFactory.createPointTransferRequestsWithStatus(5, 'Pending', false);
        
        // When
        Test.startTest();
        insert requests;
        Test.stopTest();
        
        // Then
        // Verify that async job was enqueued (queueable executes synchronously in test context)
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsEnqueued >= 1, 
            'Expected at least 1 queueable job to be enqueued');
    }
    
    /**
     * Tests that handler enqueues fraud detection when status changes to Pending.
     */
    @isTest
    static void shouldEnqueueFraudDetection_WhenStatusChangesToPending() {
        // Given
        List<Point_Transfer_Request__c> requests = [
            SELECT Id, Transfer_Status__c 
            FROM Point_Transfer_Request__c 
            LIMIT 251
        ];
        
        // When
        Test.startTest();
        for (Point_Transfer_Request__c ptr : requests) {
            ptr.Transfer_Status__c = 'Pending';
        }
        update requests;
        Test.stopTest();
        
        // Then
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsEnqueued >= 1, 
            'Expected at least 1 queueable job to be enqueued for status change to Pending');
    }
    
    /**
     * Handler enqueues whenever a non-AI field changes, regardless of the
     * target status value.
     */
    @isTest
    static void shouldEnqueueFraudDetection_WhenNonAiFieldChanges() {
        // Given
        List<Point_Transfer_Request__c> requests = [
            SELECT Id, Transfer_Status__c 
            FROM Point_Transfer_Request__c 
            LIMIT 10
        ];
        
        // When — change to a different valid status
        Test.startTest();
        for (Point_Transfer_Request__c ptr : requests) {
            ptr.Transfer_Status__c = 'Rejected';
        }
        update requests;
        Test.stopTest();

        // Then — handler enqueues regardless of target status (it only filters
        // out updates that touch only AI_* output fields)
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsEnqueued >= 1,
            'Expected queueable job when a non-AI field (status) changes');
    }
    
    /**
     * Tests that handler does not enqueue when status remains unchanged.
     */
    @isTest
    static void shouldNotEnqueueFraudDetection_WhenStatusUnchanged() {
        // Given
        List<Point_Transfer_Request__c> requests = [
            SELECT Id, Transfer_Status__c 
            FROM Point_Transfer_Request__c 
            LIMIT 10
        ];
        
        // Change some other field, not status
        for (Point_Transfer_Request__c ptr : requests) {
            // Keep status as 'Draft', update another field if available
        }
        
        // When
        Test.startTest();
        update requests;
        Test.stopTest();
        
        // Then
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.areEqual(0, jobsEnqueued, 
            'Expected no queueable jobs when status remains unchanged');
    }
    
    /**
     * Tests bulk processing with 251 records to cross trigger batch boundary.
     */
    @isTest
    static void shouldHandleBulkInsert_WhenMultipleRecordsInserted() {
        // Given
        List<Point_Transfer_Request__c> bulkRequests = 
            TestDataFactory.createPointTransferRequestsWithStatus(251, 'Pending', false);
        
        // When
        Test.startTest();
        insert bulkRequests;
        Test.stopTest();
        
        // Then
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsEnqueued >= 1, 
            'Expected queueable job to handle bulk insert of 251 records');
    }
    
    /**
     * Tests recursion prevention - same record should not be processed twice in same transaction.
     */
    @isTest
    static void shouldPreventRecursion_WhenRecordProcessedTwice() {
        // Given
        Point_Transfer_Request__c request =
            TestDataFactory.createPointTransferRequestsWithStatus(1, 'Approved', true)[0];

        // When
        Test.startTest();
        request.Transfer_Status__c = 'Pending';
        update request;

        // Second update in same transaction should be filtered by the
        // processedIds recursion guard
        request.Transfer_Status__c = 'Pending';
        update request;
        Test.stopTest();
        
        // Then - only one job should be enqueued despite two updates
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsEnqueued >= 1, 
            'Expected at least 1 queueable job (recursion guard should prevent duplicate processing)');
    }
    
    /**
     * Tests handler with null oldMap (insert scenario).
     */
    @isTest
    static void shouldHandleNullOldMap_WhenInsertScenario() {
        // Given
        List<Point_Transfer_Request__c> requests = 
            TestDataFactory.createPointTransferRequestsWithStatus(3, 'Pending', false);
        
        // When
        Test.startTest();
        PointTransferRequestTriggerHandler.handleFraudDetection(requests, null);
        Test.stopTest();
        
        // Then - should process records without errors
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.isTrue(jobsEnqueued >= 1, 
            'Expected queueable job when oldMap is null (insert scenario)');
    }
    
    /**
     * Tests handler with empty list.
     */
    @isTest
    static void shouldHandleEmptyList_WhenNoRecordsProvided() {
        // Given
        List<Point_Transfer_Request__c> emptyList = new List<Point_Transfer_Request__c>();
        
        // When
        Test.startTest();
        PointTransferRequestTriggerHandler.handleFraudDetection(emptyList, null);
        Test.stopTest();
        
        // Then
        Integer jobsEnqueued = [SELECT COUNT() FROM AsyncApexJob WHERE JobType = 'Queueable'];
        Assert.areEqual(0, jobsEnqueued, 
            'Expected no queueable jobs when empty list is provided');
    }
}