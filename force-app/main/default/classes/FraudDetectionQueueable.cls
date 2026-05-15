/**
 * Queueable job that orchestrates fraud detection processing.
 * Chunks large record sets to stay within callout governor limits
 * and chains follow-up jobs for any remaining records.
 */
public class FraudDetectionQueueable implements Queueable, Database.AllowsCallouts {

    // 1 batched ML callout + up to N prompt-template callouts per chunk.
    // Callout limit = 100, so safe ceiling is 98 records per execution.
    @TestVisible
    private static final Integer CHUNK_SIZE = 95;

    private List<Id> recordIds;

    public FraudDetectionQueueable(Set<Id> recordIds) {
        this.recordIds = new List<Id>(recordIds);
    }

    public void execute(QueueableContext context) {
        System.debug('>>> [QUEUEABLE] execute() started — total records: ' + recordIds.size() + ', chunk size: ' + CHUNK_SIZE);

        List<Id> currentChunk = new List<Id>();
        List<Id> remaining = new List<Id>();

        for (Integer i = 0; i < recordIds.size(); i++) {
            if (i < CHUNK_SIZE) {
                currentChunk.add(recordIds[i]);
            } else {
                remaining.add(recordIds[i]);
            }
        }

        System.debug('>>> [QUEUEABLE] Processing chunk of ' + currentChunk.size() + ' records, ' + remaining.size() + ' remaining for chaining');

        if (!currentChunk.isEmpty()) {
            FraudDetectionService.processBulk(new Set<Id>(currentChunk));
        }

        if (!remaining.isEmpty()) {
            System.debug('>>> [QUEUEABLE] Chaining follow-up queueable for ' + remaining.size() + ' remaining records');
            System.enqueueJob(
                new FraudDetectionQueueable(new Set<Id>(remaining))
            );
        }

        System.debug('>>> [QUEUEABLE] execute() completed');
    }
}
