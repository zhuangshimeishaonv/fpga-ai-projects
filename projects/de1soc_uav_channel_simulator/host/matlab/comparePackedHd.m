function metrics = comparePackedHd(referenceFile, boardFile)
%COMPAREPACKEDHD Compare packed [real(H), imag(H), D] single-precision rows.

reference = readTriples(referenceFile);
board = readTriples(boardFile);
assert(isequal(size(reference), size(board)), ...
    "ChannelRegression:Shape", "Reference and board shapes differ.");

hReference = complex(double(reference(:, 1)), double(reference(:, 2)));
hBoard = complex(double(board(:, 1)), double(board(:, 2)));
dReference = double(reference(:, 3));
dBoard = double(board(:, 3));
validReference = isfinite(hReference) & hReference ~= 0 & ...
    isfinite(dReference) & dReference > 0 & dReference < 1;
validBoard = isfinite(hBoard) & hBoard ~= 0 & ...
    isfinite(dBoard) & dBoard > 0 & dBoard < 1;
assert(any(validReference), "ChannelRegression:Empty", ...
    "The reference contains no valid paths.");

errorPower = sum(abs(hBoard(validReference) - hReference(validReference)).^2);
signalPower = sum(abs(hReference(validReference)).^2);
if errorPower == 0
    hNmseDb = -Inf;
else
    hNmseDb = 10 * log10(errorPower / signalPower);
end

metrics = struct( ...
    "hNmseDb", hNmseDb, ...
    "maximumDelayErrorSamples", ...
        max(abs(dBoard(validReference) - dReference(validReference))) * 100e6, ...
    "pathMaskEqual", isequal(validReference, validBoard), ...
    "validPaths", nnz(validReference), ...
    "sampleCount", size(reference, 1));
end

function triples = readTriples(fileName)
fileId = fopen(fileName, "rb", "ieee-le");
cleanup = onCleanup(@() fclose(fileId));
values = fread(fileId, [3 Inf], "single=>single");
assert(mod(numel(values), 3) == 0, "ChannelRegression:Layout", ...
    "Packed H/D file is not a whole number of triples.");
triples = values.';
end
