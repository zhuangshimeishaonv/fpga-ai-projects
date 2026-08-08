classdef BoardParameterCorrespondenceTest < matlab.unittest.TestCase
    properties (Constant)
        CaseNames = ["baseline", "rx_linear", "tx_circle", "rx_speed", ...
            "tx_speed", "window_rate", "carrier_500m"]
    end

    properties (TestParameter)
        CaseName = struct( ...
            "baseline", "baseline", ...
            "rxLinear", "rx_linear", ...
            "txCircle", "tx_circle", ...
            "rxSpeed", "rx_speed", ...
            "txSpeed", "tx_speed", ...
            "windowRate", "window_rate", ...
            "carrier500m", "carrier_500m")
        ChangedCaseName = struct( ...
            "rxLinear", "rx_linear", ...
            "txCircle", "tx_circle", ...
            "rxSpeed", "rx_speed", ...
            "txSpeed", "tx_speed", ...
            "windowRate", "window_rate", ...
            "carrier500m", "carrier_500m")
    end

    properties
        DataRoot
    end

    methods (TestMethodSetup)
        function locateRegressionData(testCase)
            testFile = mfilename("fullpath");
            projectRoot = fileparts(fileparts(fileparts(fileparts(testFile))));
            addpath(fullfile(projectRoot, "host", "matlab"));
            testCase.DataRoot = fullfile(projectRoot, "verification", ...
                "hardware", "20260802_parameter_sweep");
        end
    end

    methods (Test)
        function boardMatchesReferenceForEveryParameter(testCase, CaseName)
            metrics = testCase.metricsFor(CaseName);
            testCase.verifyLessThanOrEqual(metrics.hNmseDb, -100);
            testCase.verifyLessThanOrEqual( ...
                metrics.maximumDelayErrorSamples, 0.5);
            testCase.verifyTrue(metrics.pathMaskEqual);
        end

        function eachParameterChangesGeneratedData(testCase, ChangedCaseName)
            baseline = testCase.readCase("baseline", "board_hd.bin");
            candidate = testCase.readCase(ChangedCaseName, "board_hd.bin");
            testCase.verifyFalse(isequal(baseline, candidate));
        end
    end

    methods (Access = private)
        function metrics = metricsFor(testCase, caseName)
            caseRoot = fullfile(testCase.DataRoot, caseName);
            metrics = comparePackedHd( ...
                fullfile(caseRoot, "reference_hd.bin"), ...
                fullfile(caseRoot, "board_hd.bin"));
        end

        function bytes = readCase(testCase, caseName, fileName)
            path = fullfile(testCase.DataRoot, caseName, fileName);
            fileId = fopen(path, "rb");
            testCase.assertNotEqual(fileId, -1, "Missing " + path);
            cleanup = onCleanup(@() fclose(fileId));
            bytes = fread(fileId, Inf, "uint8=>uint8");
        end
    end
end
