// Probe ConnectApi.EinsteinLLM to find the right combination of
// capability + applicationName + param key prefix.

void runOne(String label, String capability, String appName, Boolean inputPrefix) {
    System.debug('===== ' + label + ' =====');
    try {
        ConnectApi.WrappedValue v1 = new ConnectApi.WrappedValue();
        v1.value = '29.05';
        ConnectApi.WrappedValue v2 = new ConnectApi.WrappedValue();
        v2.value = 'Is_VPN_Proxy__c, Geo_City_Country__c';

        Map<String, ConnectApi.WrappedValue> params = new Map<String, ConnectApi.WrappedValue>();
        if (inputPrefix) {
            params.put('Input:Risk_Score', v1);
            params.put('Input:Top_Predictors', v2);
        } else {
            params.put('Risk_Score', v1);
            params.put('Top_Predictors', v2);
        }

        ConnectApi.EinsteinPromptTemplateGenerationsInput input =
            new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        input.inputParams = params;
        input.isPreview = false;

        if (appName != null) {
            ConnectApi.EinsteinLlmAdditionalConfigInput cfg =
                new ConnectApi.EinsteinLlmAdditionalConfigInput();
            cfg.applicationName = appName;
            input.additionalConfig = cfg;
        }

        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation out =
            ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(
                'Fraud_Reasoning_Generator', capability, input);

        if (out != null && out.generations != null && !out.generations.isEmpty()) {
            System.debug('SUCCESS: ' + out.generations[0].text);
        } else {
            System.debug('EMPTY response');
        }
    } catch (Exception e) {
        System.debug('FAIL [' + e.getTypeName() + ']: ' + e.getMessage());
        if (e.getStackTraceString() != null) {
            System.debug('Stack: ' + e.getStackTraceString().abbreviate(800));
        }
    }
}

runOne('A: Flex + PromptBuilderPreview + Input: prefix', 'Flex', 'PromptBuilderPreview', true);
runOne('B: Flex + PromptBuilderPreview + no prefix',     'Flex', 'PromptBuilderPreview', false);
runOne('C: Flex + Default + Input: prefix',              'Flex', 'Default',              true);
runOne('D: Flex + null appName + Input: prefix',         'Flex', null,                   true);
runOne('E: einstein_gpt__flex + PromptBuilderPreview',   'einstein_gpt__flex', 'PromptBuilderPreview', true);
runOne('F: FlexTemplate + PromptBuilderPreview',         'FlexTemplate', 'PromptBuilderPreview', true);
