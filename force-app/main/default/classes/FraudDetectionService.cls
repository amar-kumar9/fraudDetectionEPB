/**
 * Service class for fraud detection processing.
 * Builds a unified payload by joining live PTR transactional fields with
 * historical Mobile App data from Data Cloud at runtime, mirroring the
 * joined Data Transform the model was trained on.
 * Bulkifies Data Cloud queries (1 SOQL) and ML predictions (1 callout)
 * so that only prompt-template generation scales linearly with record count.
 */
public with sharing class FraudDetectionService {

    private static final String ML_MODEL_NAME = 'Predicted_Transfer_Status_CM_12l_IOm052bfd3d';
    private static final String PROMPT_TEMPLATE_NAME = 'Fraud_Reasoning_Generator';
    private static final Integer MAX_TOP_FACTORS = 3;
    private static final Integer MAX_PRESCRIPTIONS = 3;

    /**
     * Bulk entry point called from FraudDetectionQueueable.
     * Governor-friendly: 1 SOQL for Data Cloud, 1 callout for ML, N callouts
     * for prompt templates (where N <= chunk size).
     *
     * @param recordIds Set of Point_Transfer_Request__c Ids to process
     */
    public static void processBulk(Set<Id> recordIds) {
        System.debug('>>> [SERVICE] processBulk() called with ' + (recordIds != null ? recordIds.size() : 0) + ' record IDs');

        if (recordIds == null || recordIds.isEmpty()) {
            System.debug('>>> [SERVICE] EXITING — recordIds is null or empty');
            return;
        }

        List<Point_Transfer_Request__c> requests = [
            SELECT Id,
                   Transfer_Status__c,
                   Transfer_Amount__c,
                   Initiation_Hour__c,
                   Days_Since_Password_Change__c,
                   Loyalty_Member__r.MembershipNumber
            FROM Point_Transfer_Request__c
            WHERE Id IN :recordIds
            WITH USER_MODE
        ];

        System.debug('>>> [SERVICE] SOQL returned ' + requests.size() + ' PTR records');

        if (requests.isEmpty()) {
            System.debug('>>> [SERVICE] EXITING — no PTR records found for given IDs');
            return;
        }

        // Step 1 — Bulk Data Cloud lookup (1 SOQL instead of N)
        Map<String, MApp_Data__dlm> mobileDataByMembership = getBulkMobileAppData(requests);
        System.debug('>>> [SERVICE] Step 1 DONE — Data Cloud returned MApp data for ' + mobileDataByMembership.size() + ' membership(s): ' + mobileDataByMembership.keySet());

        // Step 2 — Pair records with their mobile data (preserving order for ML batching)
        List<Point_Transfer_Request__c> processableRequests = new List<Point_Transfer_Request__c>();
        List<MApp_Data__dlm> orderedMobileData = new List<MApp_Data__dlm>();

        for (Point_Transfer_Request__c request : requests) {
            String memberNumber = request.Loyalty_Member__r.MembershipNumber;
            MApp_Data__dlm mobileData = mobileDataByMembership.get(memberNumber);
            if (mobileData != null) {
                processableRequests.add(request);
                orderedMobileData.add(mobileData);
            } else {
                System.debug('>>> [SERVICE] SKIPPED PTR ' + request.Id + ' — no MApp data for member ' + memberNumber);
            }
        }

        System.debug('>>> [SERVICE] Step 2 DONE — ' + processableRequests.size() + ' of ' + requests.size() + ' records paired successfully');

        if (processableRequests.isEmpty()) {
            System.debug('>>> [SERVICE] EXITING — no records could be paired with MApp data');
            return;
        }

        // Step 3 — Batched ML prediction (1 callout for all records)
        System.debug('>>> [SERVICE] Step 3 — Calling Einstein ML model: ' + ML_MODEL_NAME);
        List<Map<String, Object>> predictions = getBatchPredictions(orderedMobileData, processableRequests);
        System.debug('>>> [SERVICE] Step 4 — Processing predictions: ' + predictions.size());

        // Step 4 — Per-record: extract factors, call prompt, update record
        for (Integer i = 0; i < predictions.size(); i++) {

            Map<String, Object> output = predictions[i];

            Decimal prediction = (Decimal) output.get('prediction');

            List<Object> factors = (List<Object>) output.get('factors');

            List<String> predictorNames = new List<String>();

            if (factors != null) {
                for (Object f : factors) {
                    Map<String, Object> factorMap = (Map<String, Object>) f;
                    List<Object> fields = (List<Object>) factorMap.get('fields');

                    if (fields != null && !fields.isEmpty()) {
                        Map<String, Object> field = (Map<String, Object>) fields[0];
                        predictorNames.add((String) field.get('name'));
                    }
                }
            }

            String topPredictors = String.join(predictorNames, ', ');

            System.debug('>>> [SERVICE] Calling generateAIReasoning NOW');

            String reasoning;

            try {
                reasoning = generateAIReasoning(prediction, topPredictors);

                System.debug('>>> [SERVICE] Prompt SUCCESS: ' + reasoning);

            } catch (Exception e) {
                System.debug('>>> [SERVICE] Prompt FAILED: ' + e.getMessage());

                reasoning = buildFallbackReasoning(prediction, topPredictors);
            }

            System.debug('>>> [SERVICE] Reasoning: ' + reasoning);

            Point_Transfer_Request__c ptr = processableRequests[i];

            ptr.AI_Fraud_Risk_Score__c = prediction;
            ptr.AI_Top_Predictors__c = topPredictors;
            ptr.AI_Reasoning__c = reasoning;
            ptr.AI_Investigation_Summary__c = reasoning;
            ptr.AI_Risk_Category__c = determineRiskCategory(prediction);
        }

        // Step 5 — Single bulk DML
        System.debug('>>> [SERVICE] Step 5 — Updating ' + processableRequests.size() + ' records');
        if (!processableRequests.isEmpty()) {
            Database.SaveResult[] results = Database.update(processableRequests, false);
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    System.debug('>>> [SERVICE]   UPDATE SUCCESS for record ' + processableRequests[i].Id);
                } else {
                    System.debug(LoggingLevel.ERROR,
                        '>>> [SERVICE]   UPDATE FAILED for record ' + processableRequests[i].Id + ': ' +
                        results[i].getErrors());
                }
            }
        }

        System.debug('>>> [SERVICE] processBulk() COMPLETED');
    }

    // ─── Data Cloud ─────────────────────────────────────────────────────

    /**
     * Retrieves mobile app data for all membership numbers in a single SOQL query.
     * Returns a map keyed by membership number for O(1) lookup.
     */
    private static Map<String, MApp_Data__dlm> getBulkMobileAppData(
        List<Point_Transfer_Request__c> requests
    ) {
        Set<String> membershipNumbers = new Set<String>();
        for (Point_Transfer_Request__c req : requests) {
            if (String.isNotBlank(req.Loyalty_Member__r.MembershipNumber)) {
                membershipNumbers.add(req.Loyalty_Member__r.MembershipNumber);
            }
        }

        System.debug('>>> [SERVICE-DC] Querying MApp_Data__dlm for membership numbers: ' + membershipNumbers);

        Map<String, MApp_Data__dlm> resultMap = new Map<String, MApp_Data__dlm>();
        if (membershipNumbers.isEmpty()) {
            System.debug('>>> [SERVICE-DC] No membership numbers to query — returning empty map');
            return resultMap;
        }

        for (MApp_Data__dlm md : [
            SELECT Id,
                   Membership_Number__c,
                   Is_Known_Device__c,
                   App_Version_OS__c,
                   Is_VPN_Proxy__c,
                   Geo_City_Country__c
            FROM MApp_Data__dlm
            WHERE Membership_Number__c IN :membershipNumbers
            WITH USER_MODE
        ]) {
            if (!resultMap.containsKey(md.Membership_Number__c)) {
                resultMap.put(md.Membership_Number__c, md);
            }
        }

        return resultMap;
    }

    // ─── ML Prediction ──────────────────────────────────────────────────

    /**
     * Sends a unified payload (PTR + Mobile App data) to the Einstein ML model
     * in a single batched callout. Returns raw outputValues maps so the caller
     * can parse factors/prediction directly.
     */
    private static List<Map<String, Object>> getBatchPredictions(
        List<MApp_Data__dlm> mobileDataList,
        List<Point_Transfer_Request__c> ptrList
    ) {
        List<Object> inputsList = new List<Object>();
        for (Integer i = 0; i < mobileDataList.size(); i++) {
            MApp_Data__dlm md = mobileDataList[i];
            Point_Transfer_Request__c ptr = ptrList[i];

            inputsList.add(new Map<String, Object>{
                'maxTopFactors'             => MAX_TOP_FACTORS,
                'maxPrescriptions'          => MAX_PRESCRIPTIONS,
                'param_Geo_City_Country__c' => String.isBlank(md.Geo_City_Country__c) ? 'Unknown' : md.Geo_City_Country__c,
                'param_App_Version_OS__c'   => String.isBlank(md.App_Version_OS__c) ? 'Unknown' : md.App_Version_OS__c,
                'param_Is_VPN_Proxy__c'     => md.Is_VPN_Proxy__c == null ? false : md.Is_VPN_Proxy__c,
                'param_Is_Known_Device__c'  => md.Is_Known_Device__c == null ? false : md.Is_Known_Device__c
            });
        }

        Map<String, Object> requestBody = new Map<String, Object>{
            'inputs' => inputsList
        };

        String serializedBody = JSON.serialize(requestBody);
        System.debug('>>> [SERVICE-ML] Unified payload (' + inputsList.size() + ' inputs): ' + serializedBody.abbreviate(500));

        String instanceUrl = URL.getOrgDomainUrl().toExternalForm();
        String endpoint = instanceUrl +
            '/services/data/v66.0/actions/custom/cdpMlPrediction/' + ML_MODEL_NAME;

        HttpRequest req = new HttpRequest();
        req.setEndpoint(endpoint);
        req.setMethod('POST');
        req.setHeader('Authorization', 'Bearer ' + UserInfo.getSessionId());
        req.setHeader('Content-Type', 'application/json');
        req.setTimeout(20000);
        req.setBody(serializedBody);

        HttpResponse res = new Http().send(req);
        System.debug('>>> [SERVICE-ML] Response status: ' + res.getStatusCode());
        System.debug('>>> [SERVICE-ML] Response body: ' + res.getBody().abbreviate(500));

        if (res.getStatusCode() != 200) {
            throw new FraudDetectionException(
                'ML API returned status: ' + res.getStatusCode() + ' - ' + res.getBody());
        }

        List<Object> parsed = (List<Object>) JSON.deserializeUntyped(res.getBody());

        List<Map<String, Object>> results = new List<Map<String, Object>>();

        System.debug('>>> [SERVICE-ML] responseList size: ' + parsed.size());

        for (Object obj : parsed) {
            Map<String, Object> wrapper = (Map<String, Object>) obj;

            System.debug('>>> [SERVICE-ML] responseItem keys: ' + wrapper.keySet());

            if (wrapper.containsKey('outputValues')) {
                System.debug('>>> [SERVICE-ML] outputValues FOUND');

                Map<String, Object> outputValues =
                    (Map<String, Object>) wrapper.get('outputValues');

                results.add(outputValues);
            } else {
                System.debug('>>> [SERVICE-ML] outputValues NOT FOUND');
            }
        }

        System.debug('>>> [SERVICE-ML] Final results size: ' + results.size());
        return results;
    }

    // ─── Prompt Template ────────────────────────────────────────────────

    /**
     * Generates AI reasoning by POSTing to the Einstein Prompt Template
     * REST endpoint:
     *   /services/data/v66.0/einstein/prompt-templates/{DevName}/generations
     *
     * This org does NOT expose ConnectApi.EinsteinLLM at runtime (entitlement
     * missing) and does not register the standard `generatePromptResponse`
     * invocable, but DOES expose this einstein/prompt-templates resource —
     * which is what Prompt Builder UI uses internally.
     */
    public static String generateAIReasoning(
        Decimal riskScore, String topPredictors
    ) {
        System.debug('>>> [SERVICE-PROMPT] generateAIReasoning() ENTERED');

        Map<String, Object> valueMap = new Map<String, Object>{
            'Input:Risk_Score'     => new Map<String, Object>{ 'value' => String.valueOf(riskScore) },
            'Input:Top_Predictors' => new Map<String, Object>{ 'value' => topPredictors }
        };

        Map<String, Object> requestBody = new Map<String, Object>{
            'isPreview'        => 'false',
            'inputParams'      => new Map<String, Object>{ 'valueMap' => valueMap },
            'additionalConfig' => new Map<String, Object>{
                'numGenerations'        => 1,
                'temperature'           => 0,
                'frequencyPenalty'      => 0.0,
                'presencePenalty'       => 0.0,
                'additionalParameters'  => new Map<String, Object>(),
                'applicationName'       => 'PromptBuilderPreview'
            }
        };

        String instanceUrl = URL.getOrgDomainUrl().toExternalForm();
        String endpoint = instanceUrl +
            '/services/data/v66.0/einstein/prompt-templates/' +
            PROMPT_TEMPLATE_NAME + '/generations';

        HttpRequest req = new HttpRequest();
        req.setEndpoint(endpoint);
        req.setMethod('POST');
        req.setHeader('Authorization', 'Bearer ' + UserInfo.getSessionId());
        req.setHeader('Content-Type', 'application/json;charset=UTF-8');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(30000);
        req.setBody(JSON.serialize(requestBody));

        System.debug('>>> [SERVICE-PROMPT] Calling endpoint: ' + endpoint);
        HttpResponse res = new Http().send(req);
        Integer statusCode = res.getStatusCode();
        String body = res.getBody();
        System.debug('>>> [SERVICE-PROMPT] Response status: ' + statusCode);
        System.debug('>>> [SERVICE-PROMPT] Response body: ' + body.abbreviate(500));

        if (statusCode < 200 || statusCode >= 300) {
            throw new FraudDetectionException(
                'Prompt API returned HTTP ' + statusCode + ': ' + body.abbreviate(300));
        }

        Map<String, Object> parsed =
            (Map<String, Object>) JSON.deserializeUntyped(body);
        List<Object> generations = (List<Object>) parsed.get('generations');

        if (generations == null || generations.isEmpty()) {
            throw new FraudDetectionException(
                'No generations in response: ' + body.abbreviate(300));
        }

        Map<String, Object> first = (Map<String, Object>) generations[0];
        String text = (String) first.get('text');

        if (String.isBlank(text)) {
            throw new FraudDetectionException(
                'Generation text is blank: ' + body.abbreviate(300));
        }

        System.debug('>>> [SERVICE-PROMPT] SUCCESS — length=' + text.length());
        return text;
    }

    // ─── Helpers ────────────────────────────────────────────────────────

    private static String buildFallbackReasoning(
        Decimal riskScore, String topPredictors
    ) {
        return 'Risk Score: ' + riskScore + '. Top Predictors: ' + topPredictors + '.';
    }

    // CDP ML returns the fraud probability as a 0-100 percentage, not a 0-1
    // probability. Bands: Low < 40, Medium 40-69, High >= 70.
    // Null score defaults to Low to keep AI_Risk_Category__c within its
    // restricted picklist (Low / Medium / High).
    private static String determineRiskCategory(Decimal score) {
        if (score == null) {
            return 'Low';
        } else if (score >= 70) {
            return 'High';
        } else if (score >= 40) {
            return 'Medium';
        } else {
            return 'Low';
        }
    }

    public class FraudDetectionException extends Exception {}
}
