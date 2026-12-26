@{
    # Used by Build.cmd and by hand:
    #   Invoke-ScriptAnalyzer -Path .\src -Settings .\PSScriptAnalyzerSettings.psd1
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Event handlers and dialogs change UI state; they are not cmdlets that need -WhatIf.
        'PSUseShouldProcessForStateChangingFunctions'
        # Empty catches are deliberate best-effort steps (window icon, settings, logging, cleanup).
        'PSAvoidUsingEmptyCatchBlock'
        # WPF event handlers keep the standard (sender, e) signature even when one is unused.
        'PSReviewUnusedParameter'
        # The script is split into src\parts that run as one script. Window controls are found in one
        # part and used in others, which this rule (it looks at one file at a time) reads as unused.
        'PSUseDeclaredVarsMoreThanAssignments'
    )
}
