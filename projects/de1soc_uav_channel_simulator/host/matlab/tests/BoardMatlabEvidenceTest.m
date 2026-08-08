classdef BoardMatlabEvidenceTest < matlab.unittest.TestCase
    properties
        Metrics
        DataRoot
        FigureRoot
    end

    methods (TestClassSetup)
        function generateEvidence(testCase)
            testFile = mfilename("fullpath");
            projectRoot = fileparts(fileparts(fileparts(fileparts(testFile))));
            addpath(fullfile(projectRoot, "host", "matlab"));
            testCase.Metrics = exportBoardMatlabEvidence(projectRoot);
            testCase.DataRoot = fullfile(projectRoot, "output", "data", ...
                "20260802_board_matlab_evidence");
            testCase.FigureRoot = fullfile(projectRoot, "output", "pdf", ...
                "20260802_board_matlab_evidence_assets");
        end
    end

    methods (Test)
        function hMatchesAtMinus100Db(testCase)
            testCase.verifyLessThanOrEqual(testCase.Metrics.hNmseDb, -100);
            testCase.verifyTrue(testCase.Metrics.pathMaskEqual);
        end

        function delayMatchesHalfSample(testCase)
            testCase.verifyLessThanOrEqual( ...
                testCase.Metrics.maximumDelayErrorSamples, 0.5);
        end

        function clusterCoordinatesAreStationary(testCase)
            testCase.verifyEqual(testCase.Metrics.boardSceneFlags, 1);
            testCase.verifyEqual( ...
                testCase.Metrics.maximumBoardClusterDriftMetres, 0);
            testCase.verifyGreaterThan(testCase.Metrics.boardClusterBirths, 0);
            testCase.verifyGreaterThan(testCase.Metrics.boardClusterDeaths, 0);
        end

        function allExportsExist(testCase)
            expectedData = ["board_export.mat", "matlab_reference_export.mat", ...
                "board_hd.csv", "matlab_reference_hd.csv", ...
                "board_cluster_scene.csv", ...
                "matlab_reference_cluster_scene.csv", "metrics.json"];
            expectedFigures = ["01_cir_overlay.png", ...
                "02_h_coefficient_error.png", "03_delay_error.png", ...
                "04_pdp_heatmaps.png", "05_cluster_lifecycle.png"];
            testCase.verifyTrue(all(isfile(fullfile(testCase.DataRoot, expectedData))));
            testCase.verifyTrue(all(isfile(fullfile(testCase.FigureRoot, expectedFigures))));
        end
    end
end
