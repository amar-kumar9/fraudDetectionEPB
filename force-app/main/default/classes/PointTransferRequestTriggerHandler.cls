/**
 * Handler for Point_Transfer_Request__c trigger.
 * Enqueues a FraudDetectionQueueable for async, chunked processing.
 * Guards against recursive invocation from the Queueable's DML writeback.
 */
public with sharing class PointTransferRequestTriggerHandler {

    private static Set<Id> processedIds = new Set<Id>();

    private static final Set<String> AI_OUTPUT_FIELDS = new Set<String>{
        'AI_Fraud_Risk_Score__c',
        'AI_Top_Predictors__c',
        'AI_Investigation_Summary__c',
        'AI_Reasoning__c',
        'AI_Risk_Category__c'
    };

    /**
     * Populates derived fields before insert so the ML pipeline
     * always has complete data. Runs in before-insert context.
     */
    public static void populateDefaults(List<Point_Transfer_Request__c> newRecords) {
        for (Point_Transfer_Request__c rec : newRecords) {
            System.debug('>>> populateDefaults BEFORE: ' + rec.Initiation_Hour__c);

            if (rec.Initiation_Hour__c == null) {
                rec.Initiation_Hour__c = System.now().hour();
            }

            System.debug('>>> populateDefaults AFTER: ' + rec.Initiation_Hour__c);
        }
    }

    /**
     * Collects eligible record Ids and enqueues a single Queueable job.
     * Skips invocation when already inside an async context (the Queueable
     * writes results back to the same records, which re-fires this trigger).
     * On update, only re-processes records whose non-AI fields changed.
     */
    public static void handleFraudDetection(
        List<Point_Transfer_Request__c> newRecords,
        Map<Id, Point_Transfer_Request__c> oldMap
    ) {
        System.debug('>>> [TRIGGER-HANDLER] handleFraudDetection called with ' + newRecords.size() + ' records');

        if (System.isFuture() || System.isQueueable() || System.isBatch()) {
            System.debug('>>> [TRIGGER-HANDLER] SKIPPED — running inside async context (isFuture=' + System.isFuture() + ', isQueueable=' + System.isQueueable() + ', isBatch=' + System.isBatch() + ')');
            return;
        }

        Set<Id> recordsToProcess = new Set<Id>();

        for (Point_Transfer_Request__c ptr : newRecords) {
            if (processedIds.contains(ptr.Id)) {
                System.debug('>>> [TRIGGER-HANDLER] SKIPPED record ' + ptr.Id + ' — already processed (recursion guard)');
                continue;
            }

            if (oldMap != null && oldMap.containsKey(ptr.Id)) {
                if (!hasRelevantFieldChange(ptr, oldMap.get(ptr.Id))) {
                    System.debug('>>> [TRIGGER-HANDLER] SKIPPED record ' + ptr.Id + ' — no relevant field change (AI-only update)');
                    continue;
                }
            }

            recordsToProcess.add(ptr.Id);
            processedIds.add(ptr.Id);
        }

        System.debug('>>> [TRIGGER-HANDLER] Records eligible for processing: ' + recordsToProcess.size() + ' — IDs: ' + recordsToProcess);

        if (!recordsToProcess.isEmpty()
            && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
            System.enqueueJob(new FraudDetectionQueueable(recordsToProcess));
            System.debug('>>> [TRIGGER-HANDLER] FraudDetectionQueueable ENQUEUED successfully');
        } else if (recordsToProcess.isEmpty()) {
            System.debug('>>> [TRIGGER-HANDLER] No records to process — queueable NOT enqueued');
        } else {
            System.debug('>>> [TRIGGER-HANDLER] Queueable limit reached (' + Limits.getQueueableJobs() + '/' + Limits.getLimitQueueableJobs() + ') — queueable NOT enqueued');
        }
    }

    /**
     * Returns true when any field OTHER than the AI output fields has changed.
     */
    private static Boolean hasRelevantFieldChange(
        Point_Transfer_Request__c newRec,
        Point_Transfer_Request__c oldRec
    ) {
        Map<String, Object> newFields = newRec.getPopulatedFieldsAsMap();
        Map<String, Object> oldFields = oldRec.getPopulatedFieldsAsMap();

        for (String fieldName : newFields.keySet()) {
            if (AI_OUTPUT_FIELDS.contains(fieldName)) {
                continue;
            }
            Object newVal = newFields.get(fieldName);
            Object oldVal = oldFields.get(fieldName);
            if (String.valueOf(newVal) != String.valueOf(oldVal)) {
                return true;
            }
        }
        return false;
    }
}
