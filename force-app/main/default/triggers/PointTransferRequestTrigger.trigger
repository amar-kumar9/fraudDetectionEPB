/**
 * Trigger for Point_Transfer_Request__c object.
 * Before-insert: populates derived fields (e.g. Initiation_Hour__c).
 * After-insert/update: enqueues async fraud detection.
 */
trigger PointTransferRequestTrigger on Point_Transfer_Request__c (before insert, after insert, after update) {

    if (Trigger.isBefore && Trigger.isInsert) {
        PointTransferRequestTriggerHandler.populateDefaults(Trigger.new);
    }

    if (Trigger.isAfter) {
        if (Trigger.isInsert || Trigger.isUpdate) {
            PointTransferRequestTriggerHandler.handleFraudDetection(Trigger.new, Trigger.oldMap);
        }
    }
}
