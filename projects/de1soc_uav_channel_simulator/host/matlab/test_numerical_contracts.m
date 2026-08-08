function tests = test_numerical_contracts
%TEST_NUMERICAL_CONTRACTS Golden-vector acceptance tests for PL formats.
tests = functiontests(localfunctions);
end

function testGoldenNumerics(testCase)
projectRoot = fileparts(fileparts(fileparts(mfilename("fullpath"))));
goldenFile = fullfile(projectRoot, "verification", "golden", ...
    "channel_hd_golden.mat");
golden = load(goldenFile);
valid = golden.validMask;

quantizedH = double(golden.coeffReal) / 1048576 + ...
    1i * double(golden.coeffImag) / 1048576;
quantizedD = double(golden.delayQ) / 100e6;

hNmseDb = 10 * log10(sum(abs(quantizedH(valid) - ...
    golden.HClean(valid)).^2) / sum(abs(golden.HClean(valid)).^2));
maximumDelayErrorSamples = max(abs(double(golden.delayQ(valid)) - ...
    golden.DClean(valid) * 100e6));

[rmsReference, rmsQuantized] = rmsDelaySpread( ...
    golden.HClean, golden.DClean, quantizedH, quantizedD);
rmsCdfRelativeError = norm(sort(rmsQuantized) - sort(rmsReference)) / ...
    norm(sort(rmsReference));

acfReference = temporalAcf(golden.HClean, 5);
acfQuantized = temporalAcf(quantizedH, 5);
acfRelativeError = norm(acfQuantized - acfReference) / norm(acfReference);

convolutionNmseDb = convolutionNmse(golden, 8192);

verifyLessThanOrEqual(testCase, hNmseDb, -100);
verifyLessThanOrEqual(testCase, convolutionNmseDb, -100);
verifyLessThanOrEqual(testCase, maximumDelayErrorSamples, 0.5);
verifyLessThanOrEqual(testCase, rmsCdfRelativeError, 0.01);
verifyLessThanOrEqual(testCase, acfRelativeError, 0.01);

report = struct( ...
    "HCoefficientNmseDb", hNmseDb, ...
    "ConvolutionWorstSnapshotNmseDb", convolutionNmseDb, ...
    "MaximumDelayErrorSamples", maximumDelayErrorSamples, ...
    "RmsDelaySpreadCdfRelativeError", rmsCdfRelativeError, ...
    "TemporalAcfRelativeError", acfRelativeError, ...
    "Result", "PASS");
reportFile = fullfile(projectRoot, "verification", "golden", ...
    "numerical_contracts.json");
fileId = fopen(reportFile, "wt");
verifyGreaterThanOrEqual(testCase, fileId, 0);
cleanup = onCleanup(@() fclose(fileId));
fprintf(fileId, "%s\n", jsonencode(report, PrettyPrint=true));
clear cleanup

fprintf("H NMSE: %.3f dB\n", hNmseDb);
fprintf("Worst convolution NMSE: %.3f dB\n", convolutionNmseDb);
fprintf("Maximum D error: %.6f sample\n", maximumDelayErrorSamples);
fprintf("RMS delay-spread CDF relative error: %.4f %%\n", ...
    100 * rmsCdfRelativeError);
fprintf("Temporal ACF relative error: %.4f %%\n", ...
    100 * acfRelativeError);
end

function [reference, quantized] = rmsDelaySpread(h, d, hq, dq)
reference = [];
quantized = [];
for snapshot = 1:size(h, 1)
    referencePower = abs(h(snapshot, :)).^2;
    quantizedPower = abs(hq(snapshot, :)).^2;
    if sum(referencePower) == 0 || sum(quantizedPower) == 0
        continue
    end
    referenceMean = sum(referencePower .* d(snapshot, :)) / ...
        sum(referencePower);
    quantizedMean = sum(quantizedPower .* dq(snapshot, :)) / ...
        sum(quantizedPower);
    reference(end + 1, 1) = sqrt(sum(referencePower .* ...
        (d(snapshot, :) - referenceMean).^2) / sum(referencePower)); %#ok<AGROW>
    quantized(end + 1, 1) = sqrt(sum(quantizedPower .* ...
        (dq(snapshot, :) - quantizedMean).^2) / sum(quantizedPower)); %#ok<AGROW>
end
end

function acf = temporalAcf(h, maximumLag)
acf = zeros(maximumLag + 1, 1);
for lag = 0:maximumLag
    acf(lag + 1) = sum(h(1:end-lag, :) .* ...
        conj(h(1+lag:end, :)), "all");
end
acf = acf / acf(1);
end

function worstNmseDb = convolutionNmse(golden, sampleCount)
rng(1937, "twister");
inputFloat = 0.45 * (2 * rand(sampleCount, 1) - 1);
inputQ20 = int64(round(inputFloat * 1048576));
worstNmseDb = -Inf;
for snapshot = 1:size(golden.HClean, 1)
    if ~any(golden.validMask(snapshot, :))
        continue
    end
    reference = complex(zeros(sampleCount, 1));
    accumulatorReal = zeros(sampleCount, 1, "int64");
    accumulatorImag = zeros(sampleCount, 1, "int64");
    for path = 1:size(golden.HClean, 2)
        delay = double(golden.delayQ(snapshot, path));
        if delay >= sampleCount
            continue
        end
        destination = (delay + 1):sampleCount;
        source = 1:(sampleCount - delay);
        reference(destination) = reference(destination) + ...
            inputFloat(source) * golden.HClean(snapshot, path);
        accumulatorReal(destination) = accumulatorReal(destination) + ...
            inputQ20(source) * int64(golden.coeffReal(snapshot, path));
        accumulatorImag(destination) = accumulatorImag(destination) + ...
            inputQ20(source) * int64(golden.coeffImag(snapshot, path));
    end
    outputReal = rtlRoundAndSaturate(accumulatorReal);
    outputImag = rtlRoundAndSaturate(accumulatorImag);
    fixed = complex(double(outputReal), double(outputImag)) / 1048576;
    nmseDb = 10 * log10(sum(abs(fixed - reference).^2) / ...
        sum(abs(reference).^2));
    worstNmseDb = max(worstNmseDb, nmseDb);
end
end

function output = rtlRoundAndSaturate(accumulator)
positive = accumulator >= 0;
    accumulator(positive) = accumulator(positive) + 524288;
    accumulator(~positive) = accumulator(~positive) + 524287;
output = idivide(accumulator, int64(1048576), "floor");
output = max(int64(-1048576), min(int64(1048575), output));
end
