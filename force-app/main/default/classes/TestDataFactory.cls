/**
 * Factory class for creating fraud-detection test data.
 *
 * Point_Transfer_Request__c is a master-detail child of LoyaltyProgramMember,
 * so every PTR must have a parent member. This factory provisions the
 * Account -> Contact -> LoyaltyProgram -> LoyaltyProgramMember chain on
 * first use and caches the parent for subsequent calls within the test.
 *
 * Valid Transfer_Status__c picklist values (restricted):
 *   Pending, Approved, Rejected, Flagged for Review
 */
@isTest
public class TestDataFactory {

    private static final Set<String> VALID_STATUSES = new Set<String>{
        'Pending', 'Approved', 'Rejected', 'Flagged for Review'
    };

    private static LoyaltyProgramMember cachedMember;

    /**
     * Returns a usable LoyaltyProgramMember, creating the full hierarchy
     * (Account, Contact, LoyaltyProgram, LoyaltyProgramMember) if needed.
     * Reuses an existing program when one is already present in the org.
     */
    public static LoyaltyProgramMember getOrCreateLoyaltyMember() {
        if (cachedMember != null) {
            return cachedMember;
        }

        List<LoyaltyProgram> programs = [
            SELECT Id FROM LoyaltyProgram LIMIT 1
        ];
        Id programId;
        if (programs.isEmpty()) {
            // Fallback only — orgs running this code path are expected to
            // already have a LoyaltyProgram. Type and Status picklist values
            // depend on the Loyalty Management package; adjust if needed.
            LoyaltyProgram lp = new LoyaltyProgram(
                Name = 'Test Loyalty Program ' + System.currentTimeMillis(),
                Status = 'Active',
                Type = 'Reward'
            );
            insert lp;
            programId = lp.Id;
        } else {
            programId = programs[0].Id;
        }

        Account acct = new Account(Name = 'Test Loyalty Account');
        insert acct;

        Contact con = new Contact(
            FirstName = 'Test',
            LastName = 'Member',
            AccountId = acct.Id
        );
        insert con;

        LoyaltyProgramMember member = new LoyaltyProgramMember(
            ProgramId = programId,
            ContactId = con.Id,
            MembershipNumber = 'TEST-' + String.valueOf(System.currentTimeMillis()),
            MemberStatus = 'Active',
            MemberType = 'Individual',
            EnrollmentDate = Date.today()
        );
        insert member;

        cachedMember = member;
        return member;
    }

    /**
     * Creates Point Transfer Requests with the default ('Pending') status.
     */
    public static List<Point_Transfer_Request__c> createPointTransferRequests(
        Integer count,
        Boolean doInsert
    ) {
        return createPointTransferRequestsWithStatus(count, 'Pending', doInsert);
    }

    /**
     * Creates Point Transfer Requests with a specific Transfer_Status__c value.
     * Throws if the status is not one of the restricted picklist values.
     */
    public static List<Point_Transfer_Request__c> createPointTransferRequestsWithStatus(
        Integer count,
        String status,
        Boolean doInsert
    ) {
        if (!VALID_STATUSES.contains(status)) {
            throw new IllegalArgumentException(
                'Invalid Transfer_Status__c: "' + status +
                '". Allowed values: ' + VALID_STATUSES);
        }

        LoyaltyProgramMember parent = getOrCreateLoyaltyMember();

        List<Point_Transfer_Request__c> requests = new List<Point_Transfer_Request__c>();
        for (Integer i = 0; i < count; i++) {
            requests.add(new Point_Transfer_Request__c(
                Loyalty_Member__c = parent.Id,
                Transfer_Status__c = status,
                Transfer_Amount__c = 100,
                Recipient_Member_ID__c = 'RECIP-' + i
            ));
        }

        if (doInsert) {
            insert requests;
        }

        return requests;
    }

    /**
     * Convenience overload that also accepts a membership-number prefix so
     * each batch of PTRs can be tied to a uniquely-numbered parent member.
     * Today the parent is shared (single member per test); the prefix is
     * accepted for backwards compatibility with existing call sites.
     */
    public static List<Point_Transfer_Request__c> createPointTransferRequestsWithMembers(
        Integer count,
        String membershipNumberPrefix,
        Boolean doInsert
    ) {
        return createPointTransferRequestsWithStatus(count, 'Pending', doInsert);
    }

    public class IllegalArgumentException extends Exception {}
}
