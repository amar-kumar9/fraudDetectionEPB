// Probe value-wrapping shapes against the SAME template + capability + appName
// settings that Prompt Builder Preview uses.

void runOne(String label, Object riskValue, Object predictorsValue) {
    System.debug('===== ' + label + ' =====');
    try {
        ConnectApi.WrappedValue v1 = new ConnectApi.WrappedValue();
        v1.value = riskValue;

        ConnectApi.WrappedValue v2 = new ConnectApi.WrappedValue();
        v2.value = predictorsValue;

        Map<String, ConnectApi.WrappedValue> params =
            new Map<String, ConnectApi.WrappedValue>{
                'Input:Risk_Score'     => v1,
                'Input:Top_Predictors' => v2
            };

        ConnectApi.EinsteinPromptTemplateGenerationsInput input =
            new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        input.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
        input.additionalConfig.applicationName = 'PromptBuilderPreview';
        input.isPreview = false;
        input.inputParams = params;

        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation out =
            ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(
                'Fraud_Reasoning_Generator', 'Flex', input);

        if (out != null && out.generations != null && !out.generations.isEmpty()) {
            System.debug('SUCCESS: ' + out.generations[0].text.abbreviate(200));
        } else {
            System.debug('EMPTY response');
        }
    } catch (Exception e) {
        System.debug('FAIL: ' + e.getMessage());
    }
}

// A: plain String values (what we ship today)
runOne('A: plain String',
       '29.053081359759442',
       'Is_VPN_Proxy__c, Geo_City_Country__c, App_Version_OS__c');

// B: snippet pattern adapted - Map<String,String>{'value'=>'...'}
runOne('B: Map{value->String}',
       new Map<String, String>{'value' => '29.053081359759442'},
       new Map<String, String>{'value' => 'Is_VPN_Proxy__c, Geo_City_Country__c'});

// C: snippet pattern raw - Map<String,String>{'id'=>'...'}
runOne('C: Map{id->String}',
       new Map<String, String>{'id' => '29.053081359759442'},
       new Map<String, String>{'id' => 'Is_VPN_Proxy__c, Geo_City_Country__c'});

// D: typed primitive Decimal/String mix
runOne('D: Decimal + String',
       29.053081359759442,
       'Is_VPN_Proxy__c, Geo_City_Country__c, App_Version_OS__c');
