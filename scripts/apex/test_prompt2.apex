// Try matching what Prompt Builder Preview does: isPreview=true.
void runOne(String label, String capability, String appName,
            Boolean isPreview, Boolean inputPrefix) {
    System.debug('===== ' + label + ' =====');
    try {
        ConnectApi.WrappedValue v1 = new ConnectApi.WrappedValue();
        v1.value = '29.053081359759442';
        ConnectApi.WrappedValue v2 = new ConnectApi.WrappedValue();
        v2.value = 'Is_VPN_Proxy__c, Geo_City_Country__c, App_Version_OS__c';

        Map<String, ConnectApi.WrappedValue> params = new Map<String, ConnectApi.WrappedValue>();
        params.put(inputPrefix ? 'Input:Risk_Score'     : 'Risk_Score',     v1);
        params.put(inputPrefix ? 'Input:Top_Predictors' : 'Top_Predictors', v2);

        ConnectApi.EinsteinPromptTemplateGenerationsInput input =
            new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        input.inputParams = params;
        input.isPreview = isPreview;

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
            System.debug('SUCCESS: ' + out.generations[0].text.abbreviate(200));
        } else {
            System.debug('EMPTY response');
        }
    } catch (Exception e) {
        System.debug('FAIL: ' + e.getMessage());
    }
}

runOne('1: Flex + PromptBuilderPreview + isPreview=TRUE + Input:',  'Flex', 'PromptBuilderPreview', true,  true);
runOne('2: Flex + PromptBuilderPreview + isPreview=TRUE + bare',    'Flex', 'PromptBuilderPreview', true,  false);
runOne('3: Flex + Default + isPreview=TRUE + Input:',               'Flex', 'Default',              true,  true);
runOne('4: Flex + null + isPreview=TRUE + Input:',                  'Flex', null,                   true,  true);
runOne('5: Flex + PromptTemplateGenerationsPreview + isPreview=TRUE','Flex','PromptTemplateGenerationsPreview', true, true);
runOne('6: Flex + Copilot + isPreview=FALSE + Input:',              'Flex', 'Copilot',              false, true);
