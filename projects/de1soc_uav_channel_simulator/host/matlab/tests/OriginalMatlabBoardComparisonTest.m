classdef OriginalMatlabBoardComparisonTest < matlab.unittest.TestCase
    %ORIGINALMATLABBOARDCOMPARISONTEST Validate archived board H/D against
    % a fresh execution of the original MATLAB UAV/USV channel model.

    properties
        FreshH
        FreshD
        ArchivedH
        ArchivedD
        BoardH
        BoardD
        ValidMask
        BoardMask
        HNmseDb
        MaximumHAbsoluteError
        MaximumDelayErrorSamples
    end

    methods (TestClassSetup)
        function loadEvidence(testCase)
            testFile = mfilename("fullpath");
            projectRoot = fileparts(fileparts(fileparts(fileparts(testFile))));
            runData = load(fullfile(projectRoot, "verification", ...
                "matlab_original_run", "20260805", ...
                "original_matlab_uav_usv_compact.mat"));
            originalData = load(fullfile("E:\UAV_Channel_Simulator_Package", ...
                "01_MATLAB_App_And_Code", "data_last", "matlabdata.mat"));

            testCase.FreshH = runData.Hrun;
            testCase.FreshD = runData.Drun;
            testCase.ArchivedH = originalData.H_mat;
            testCase.ArchivedD = originalData.D_mat;
            testCase.BoardH = runData.Hb;
            testCase.BoardD = runData.Db;
            testCase.ValidMask = isfinite(testCase.FreshH) & ...
                testCase.FreshH ~= 0 & isfinite(testCase.FreshD) & ...
                testCase.FreshD > 0 & testCase.FreshD < 1;
            testCase.BoardMask = isfinite(testCase.BoardH) & ...
                testCase.BoardH ~= 0 & isfinite(testCase.BoardD) & ...
                testCase.BoardD > 0 & testCase.BoardD < 1;

            coefficientError = testCase.BoardH(testCase.ValidMask) - ...
                testCase.FreshH(testCase.ValidMask);
            testCase.HNmseDb = 10 * log10( ...
                sum(abs(coefficientError).^2) / ...
                sum(abs(testCase.FreshH(testCase.ValidMask)).^2));
            testCase.MaximumHAbsoluteError = max(abs(coefficientError));
            testCase.MaximumDelayErrorSamples = max(abs( ...
                (testCase.BoardD(testCase.ValidMask) - ...
                testCase.FreshD(testCase.ValidMask)) * 100e6));
        end
    end

    methods (Test)
        function freshRunReproducesArchivedMatlabH(testCase)
            testCase.verifyEqual(testCase.FreshH, testCase.ArchivedH, ...
                AbsTol=0);
        end

        function freshRunReproducesArchivedMatlabD(testCase)
            testCase.verifyEqual(testCase.FreshD, testCase.ArchivedD, ...
                AbsTol=0);
        end

        function boardPreservesValidPathMask(testCase)
            testCase.verifyEqual(testCase.BoardMask, testCase.ValidMask);
        end

        function boardHMeetsMinus100DbRequirement(testCase)
            testCase.verifyLessThanOrEqual(testCase.HNmseDb, -100, ...
                sprintf("Measured H NMSE is %.9f dB; max |error| is %.9g.", ...
                testCase.HNmseDb, testCase.MaximumHAbsoluteError));
        end

        function boardDMeetsHalfSampleRequirement(testCase)
            testCase.verifyLessThanOrEqual( ...
                testCase.MaximumDelayErrorSamples, 0.5, ...
                sprintf("Measured maximum D error is %.9f samples.", ...
                testCase.MaximumDelayErrorSamples));
        end
    end
end
