try {
    ConnectApi.EinsteinLlmGenerationsInput input =
        new ConnectApi.EinsteinLlmGenerationsInput();
    input.promptText = 'Say hello in 5 words.';

    ConnectApi.EinsteinLlmAdditionalConfigInput cfg =
        new ConnectApi.EinsteinLlmAdditionalConfigInput();
    cfg.applicationName = 'PromptBuilderPreview';
    input.additionalConfig = cfg;

    ConnectApi.EinsteinLLMGenerationsOutput out =
        ConnectApi.EinsteinLLM.generateMessages(
            input, 'sfdc_ai__DefaultBedrockAnthropicClaude46Sonnet', null);

    System.debug('RAW LLM SUCCESS: ' + out.generations[0].text);
} catch (Exception e) {
    System.debug('RAW LLM FAIL [' + e.getTypeName() + ']: ' + e.getMessage());
}
