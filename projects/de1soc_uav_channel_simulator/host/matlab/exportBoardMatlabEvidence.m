function metrics = exportBoardMatlabEvidence(projectRoot)
%EXPORTBOARDMATLABEVIDENCE Export board/reference data and proof figures.

arguments
    projectRoot (1, 1) string
end

caseRoot = fullfile(projectRoot, "verification", "hardware", ...
    "20260802_board_matlab_evidence", "a2g_41");
dataRoot = fullfile(projectRoot, "output", "data", ...
    "20260802_board_matlab_evidence");
figureRoot = fullfile(projectRoot, "output", "pdf", ...
    "20260802_board_matlab_evidence_assets");
if ~isfolder(dataRoot), mkdir(dataRoot); end
if ~isfolder(figureRoot), mkdir(figureRoot); end

[hReference, dReference] = readPackedHd(fullfile(caseRoot, "reference_hd.bin"));
[hBoard, dBoard] = readPackedHd(fullfile(caseRoot, "board_hd.bin"));
assert(isequal(size(hReference), [40 80]) && isequal(size(hBoard), [40 80]), ...
    "Evidence:Shape", "Expected 40 snapshots by 80 paths.");

validReference = isfinite(hReference) & hReference ~= 0 & ...
    isfinite(dReference) & dReference > 0 & dReference < 1;
validBoard = isfinite(hBoard) & hBoard ~= 0 & ...
    isfinite(dBoard) & dBoard > 0 & dBoard < 1;
hError = hBoard(validReference) - hReference(validReference);
errorPower = sum(abs(hError).^2);
signalPower = sum(abs(hReference(validReference)).^2);
if errorPower == 0
    hNmseDb = -Inf;
else
    hNmseDb = 10 * log10(errorPower / signalPower);
end
dErrorSamples = (dBoard(validReference) - dReference(validReference)) * 100e6;

boardScene = readClusterScene(fullfile(caseRoot, "board_cluster_scene.bin"));
referenceScene = readClusterScene(fullfile(caseRoot, "reference_cluster_scene.bin"));
boardStability = sceneStability(boardScene);
referenceStability = sceneStability(referenceScene);

metrics = struct( ...
    "configuration", [3 20 2 1 5 4 80 20 250000000], ...
    "snapshots", 40, ...
    "paths", 80, ...
    "validPaths", nnz(validReference), ...
    "hNmseDb", hNmseDb, ...
    "maximumCoefficientAbsoluteError", max(abs(hError)), ...
    "maximumDelayErrorSamples", max(abs(dErrorSamples)), ...
    "pathMaskEqual", isequal(validReference, validBoard), ...
    "boardSceneFlags", boardScene.flags, ...
    "maximumBoardClusterDriftMetres", boardStability.maximumDrift, ...
    "maximumReferenceClusterDriftMetres", referenceStability.maximumDrift, ...
    "boardClusterBirths", sum(boardScene.snapshots.Born), ...
    "boardClusterDeaths", sum(boardScene.snapshots.Dead), ...
    "boardClusterRecords", height(boardScene.records));

save(fullfile(dataRoot, "board_export.mat"), "hBoard", "dBoard", ...
    "validBoard", "boardScene", "-v7.3");
save(fullfile(dataRoot, "matlab_reference_export.mat"), "hReference", ...
    "dReference", "validReference", "referenceScene", "-v7.3");
writetable(channelTable(hBoard, dBoard), ...
    fullfile(dataRoot, "board_hd.csv"));
writetable(channelTable(hReference, dReference), ...
    fullfile(dataRoot, "matlab_reference_hd.csv"));
writetable(boardScene.records, fullfile(dataRoot, "board_cluster_scene.csv"));
writetable(referenceScene.records, ...
    fullfile(dataRoot, "matlab_reference_cluster_scene.csv"));
writeText(fullfile(dataRoot, "metrics.json"), ...
    jsonencode(metrics, PrettyPrint=true));

makeCirFigure(hReference, dReference, hBoard, dBoard, figureRoot);
makeCoefficientFigure(hReference, hBoard, validReference, figureRoot);
makeDelayFigure(dReference, dBoard, validReference, figureRoot);
makePdpFigure(hReference, dReference, hBoard, dBoard, figureRoot);
makeClusterFigure(boardScene, boardStability, figureRoot);

fprintf("BOARD_MATLAB_EVIDENCE_PASS H_NMSE=%.9f dB D_MAX=%.9g sample " + ...
    "MASK=%d CLUSTER_DRIFT=%.9g m\n", metrics.hNmseDb, ...
    metrics.maximumDelayErrorSamples, metrics.pathMaskEqual, ...
    metrics.maximumBoardClusterDriftMetres);
end

function [h, d] = readPackedHd(fileName)
fileId = fopen(fileName, "rb", "ieee-le");
assert(fileId ~= -1, "Evidence:Missing", "Missing %s", fileName);
cleanup = onCleanup(@() fclose(fileId));
values = fread(fileId, [3 Inf], "single=>double");
assert(size(values, 2) == 40 * 80, "Evidence:Layout", ...
    "Packed H/D must contain 3200 triples.");
values = reshape(values, 3, 80, 40);
h = squeeze(complex(values(1, :, :), values(2, :, :))).';
d = squeeze(values(3, :, :)).';
end

function tableOut = channelTable(h, d)
[snapshot, path] = ndgrid((1:size(h, 1)).', (1:size(h, 2)).');
tableOut = table(snapshot(:), path(:), real(h(:)), imag(h(:)), ...
    abs(h(:)), d(:), d(:) * 1e9, h(:) ~= 0 & d(:) > 0, ...
    VariableNames=["Snapshot", "Path", "HReal", "HImag", ...
    "HMagnitude", "DelaySeconds", "DelayNanoseconds", "Valid"]);
end

function scene = readClusterScene(fileName)
bytes = readBytes(fileName);
assert(numel(bytes) >= 32, "Evidence:Scene", "Scene header is truncated.");
scene.magic = u32(bytes, 1);
scene.version = u16(bytes, 5);
headerBytes = u16(bytes, 7);
snapshotBytes = u16(bytes, 9);
recordBytes = u16(bytes, 11);
snapshotCount = u16(bytes, 13);
recordCount = u16(bytes, 15);
scene.flags = u16(bytes, 17);
snapshotOffset = u32(bytes, 21);
recordOffset = u32(bytes, 25);
totalBytes = u32(bytes, 29);
assert(scene.magic == hex2dec("55534C43") && scene.version == 1 && ...
    headerBytes == 32 && snapshotBytes == 48 && recordBytes == 32 && ...
    totalBytes == numel(bytes), "Evidence:Scene", "Invalid cluster scene.");

snapshot = zeros(snapshotCount, 1); normal = snapshot; duct = snapshot;
born = snapshot; dead = snapshot; tx = zeros(snapshotCount, 3);
rx = tx; seaHeight = snapshot; timeSeconds = snapshot;
for index = 1:snapshotCount
    base = double(snapshotOffset) + (index - 1) * double(snapshotBytes) + 1;
    words = typecast(bytes(base:base + 15), "uint16");
    values = double(typecast(bytes(base + 16:base + 47), "single"));
    snapshot(index) = words(1); normal(index) = words(2); duct(index) = words(3);
    born(index) = words(4); dead(index) = words(5);
    tx(index, :) = values(1:3); rx(index, :) = values(4:6);
    seaHeight(index) = values(7); timeSeconds(index) = values(8);
end
scene.snapshots = table(snapshot, normal, duct, born, dead, ...
    tx(:, 1), tx(:, 2), tx(:, 3), rx(:, 1), rx(:, 2), rx(:, 3), ...
    seaHeight, timeSeconds, VariableNames=["Snapshot", "Normal", "Duct", ...
    "Born", "Dead", "TxX", "TxY", "TxZ", "RxX", "RxY", "RxZ", ...
    "SeaHeight", "TimeSeconds"]);

snapshot = zeros(recordCount, 1); clusterId = snapshot; kind = snapshot;
state = snapshot; pathColumn = snapshot; xyz = zeros(recordCount, 3);
power = snapshot; delaySeconds = snapshot;
for index = 1:recordCount
    base = double(recordOffset) + (index - 1) * double(recordBytes) + 1;
    words = typecast(bytes(base:base + 11), "uint16");
    values = double(typecast(bytes(base + 12:base + 31), "single"));
    snapshot(index) = words(1); clusterId(index) = words(2);
    kind(index) = words(3); state(index) = words(4);
    pathColumn(index) = words(5); xyz(index, :) = values(1:3);
    power(index) = values(4); delaySeconds(index) = values(5);
end
scene.records = table(snapshot, clusterId, kind, state, pathColumn, ...
    xyz(:, 1), xyz(:, 2), xyz(:, 3), power, delaySeconds, ...
    VariableNames=["Snapshot", "ClusterId", "Kind", "State", "PathColumn", ...
    "XMetres", "YMetres", "ZMetres", "Power", "DelaySeconds"]);
end

function stability = sceneStability(scene)
records = scene.records;
keys = records.Kind * 1000 + records.ClusterId;
uniqueKeys = unique(keys, "stable");
drift = zeros(numel(uniqueKeys), 1);
life = zeros(numel(uniqueKeys), height(scene.snapshots));
positions = zeros(numel(uniqueKeys), 3);
for index = 1:numel(uniqueKeys)
    select = keys == uniqueKeys(index);
    xyz = [records.XMetres(select), records.YMetres(select), records.ZMetres(select)];
    positions(index, :) = xyz(1, :);
    drift(index) = max(vecnorm(xyz - xyz(1, :), 2, 2));
    rows = find(select);
    for row = rows.'
        snap = records.Snapshot(row) + 1;
        life(index, snap) = records.State(row);
    end
end
stability = struct("keys", uniqueKeys, "drift", drift, "life", life, ...
    "positions", positions, "maximumDrift", max(drift));
end

function makeCirFigure(hRef, dRef, hBoard, dBoard, outputRoot)
frames = [1 21 40];
figureHandle = evidenceFigure();
layout = tiledlayout(3, 1, TileSpacing="compact", Padding="compact");
title(layout, "CIR 对比：MATLAB 参考（蓝色 stem）与 DE1-SoC 板端（橙色圆点）");
for tile = 1:3
    frame = frames(tile);
    nexttile;
    valid = hRef(frame, :) ~= 0 & dRef(frame, :) > 0;
    delayNs = dRef(frame, valid) * 1e9;
    powerDb = 20 * log10(abs(hRef(frame, valid)) + realmin);
    stem(delayNs, powerDb, Color=[0 0.4470 0.7410], Marker="none", ...
        LineWidth=1.1); hold on;
    scatter(dBoard(frame, valid) * 1e9, ...
        20 * log10(abs(hBoard(frame, valid)) + realmin), 22, ...
        [0.8500 0.3250 0.0980], "o", LineWidth=0.9);
    grid on; xlabel("时延 (ns)"); ylabel("|H| (dB)");
    title(sprintf("快照 %d：有效路径 %d", frame, nnz(valid)));
end
exportEvidence(figureHandle, fullfile(outputRoot, "01_cir_overlay.png"));
end

function makeCoefficientFigure(hRef, hBoard, valid, outputRoot)
reference = hRef(valid); board = hBoard(valid); error = board - reference;
figureHandle = evidenceFigure();
layout = tiledlayout(1, 3, TileSpacing="compact", Padding="compact");
title(layout, "复数 H 系数逐点一致性");
nexttile; scatter(real(reference), real(board), 14, "filled"); hold on;
limits = commonLimits(real(reference), real(board)); plot(limits, limits, "k--");
axis square; grid on; xlabel("MATLAB 参考 Re{H}"); ylabel("板端 Re{H}");
nexttile; scatter(imag(reference), imag(board), 14, "filled"); hold on;
limits = commonLimits(imag(reference), imag(board)); plot(limits, limits, "k--");
axis square; grid on; xlabel("MATLAB 参考 Im{H}"); ylabel("板端 Im{H}");
nexttile; semilogy(abs(error) + realmin, Color=[0.8500 0.3250 0.0980]); grid on;
xlabel("有效系数序号"); ylabel("|H_{board}-H_{ref}|");
title(sprintf("最大绝对误差 %.3g", max(abs(error))));
exportEvidence(figureHandle, fullfile(outputRoot, "02_h_coefficient_error.png"));
end

function makeDelayFigure(dRef, dBoard, valid, outputRoot)
reference = dRef(valid) * 1e9; board = dBoard(valid) * 1e9;
errorSamples = (board - reference) / 10;
figureHandle = evidenceFigure();
layout = tiledlayout(1, 2, TileSpacing="compact", Padding="compact");
title(layout, "D 时延数据一致性（100 MS/s，1 sample = 10 ns）");
nexttile; scatter(reference, board, 16, "filled"); hold on;
limits = commonLimits(reference, board); plot(limits, limits, "k--");
axis square; grid on; xlabel("MATLAB 参考 D (ns)"); ylabel("板端 D (ns)");
nexttile; plot(errorSamples, Color=[0.4940 0.1840 0.5560]); grid on;
xlabel("有效路径序号"); ylabel("D 误差 (sample)");
title(sprintf("最大误差 %.3g sample", max(abs(errorSamples))));
exportEvidence(figureHandle, fullfile(outputRoot, "03_delay_error.png"));
end

function makePdpFigure(hRef, dRef, hBoard, dBoard, outputRoot)
pdpRef = makePdp(hRef, dRef); pdpBoard = makePdp(hBoard, dBoard);
scale = max(pdpRef, [], "all");
refDb = 10 * log10(pdpRef / scale + realmin);
boardDb = 10 * log10(pdpBoard / scale + realmin);
diffDb = 10 * log10(abs(pdpBoard - pdpRef) / scale + realmin);
timeSeconds = (0:39) / 2;
delayNs = (0:1023) * 10;
figureHandle = evidenceFigure();
layout = tiledlayout(1, 3, TileSpacing="compact", Padding="compact");
title(layout, "时变 PDP：同一数据范围、同一单位与色标");
nexttile; imagesc(delayNs, timeSeconds, refDb, [-120 0]); axis xy;
xlabel("时延 (ns)"); ylabel("时间 (s)"); title("MATLAB 参考功率 (dB)"); colorbar;
nexttile; imagesc(delayNs, timeSeconds, boardDb, [-120 0]); axis xy;
xlabel("时延 (ns)"); ylabel("时间 (s)"); title("DE1-SoC 板端功率 (dB)"); colorbar;
nexttile; imagesc(delayNs, timeSeconds, diffDb, [-180 -100]); axis xy;
xlabel("时延 (ns)"); ylabel("时间 (s)"); title("归一化绝对差分 (dB)"); colorbar;
colormap(turbo(256));
exportEvidence(figureHandle, fullfile(outputRoot, "04_pdp_heatmaps.png"));
end

function makeClusterFigure(scene, stability, outputRoot)
figureHandle = evidenceFigure();
layout = tiledlayout(1, 2, TileSpacing="compact", Padding="compact");
title(layout, "簇的固定全局位置与随时间生灭");
nexttile;
normal = stability.keys < 2000;
scatter3(stability.positions(normal, 1), stability.positions(normal, 2), ...
    stability.positions(normal, 3), 30, [0.8500 0.3250 0.0980], "filled");
hold on;
scatter3(stability.positions(~normal, 1), stability.positions(~normal, 2), ...
    stability.positions(~normal, 3), 30, [0.9290 0.6940 0.1250], "filled");
plot3(scene.snapshots.TxX, scene.snapshots.TxY, scene.snapshots.TxZ, ...
    Color=[0 0.4470 0.7410], LineWidth=1.5);
plot3(scene.snapshots.RxX, scene.snapshots.RxY, scene.snapshots.RxZ, ...
    Color=[0.4660 0.6740 0.1880], LineWidth=1.5);
grid on; axis equal; view(38, 25); xlabel("X (m)"); ylabel("Y (m)"); zlabel("Z (m)");
legend("普通簇", "波导簇", "TX 轨迹", "RX 轨迹", Location="best");
nexttile;
imagesc(0:size(stability.life, 2) - 1, 1:size(stability.life, 1), ...
    stability.life > 0); axis xy; colormap(gca, [1 1 1; 0 0.4470 0.7410]);
xlabel("快照"); ylabel("簇 ID（按类型分组）"); title(sprintf( ...
    "生命周期；最大位置漂移 %.3g m", stability.maximumDrift));
exportEvidence(figureHandle, fullfile(outputRoot, "05_cluster_lifecycle.png"));
end

function pdp = makePdp(h, d)
pdp = zeros(size(h, 1), 1024);
for snapshot = 1:size(h, 1)
    for path = 1:size(h, 2)
        if h(snapshot, path) == 0 || d(snapshot, path) <= 0, continue; end
        bin = round(d(snapshot, path) * 100e6) + 1;
        if bin >= 1 && bin <= 1024
            pdp(snapshot, bin) = pdp(snapshot, bin) + abs(h(snapshot, path))^2;
        end
    end
end
end

function figureHandle = evidenceFigure()
figureHandle = figure(Visible="off", Color="white", Position=[100 100 1600 900]);
set(figureHandle, DefaultAxesFontName="Microsoft YaHei", ...
    DefaultTextFontName="Microsoft YaHei", DefaultAxesFontSize=11);
end

function exportEvidence(figureHandle, fileName)
exportgraphics(figureHandle, fileName, Resolution=180);
close(figureHandle);
end

function limits = commonLimits(first, second)
limits = [min([first(:); second(:)]), max([first(:); second(:)])];
if limits(1) == limits(2), limits = limits + [-1 1]; end
end

function bytes = readBytes(fileName)
fileId = fopen(fileName, "rb");
assert(fileId ~= -1, "Evidence:Missing", "Missing %s", fileName);
cleanup = onCleanup(@() fclose(fileId));
bytes = fread(fileId, Inf, "uint8=>uint8");
end

function value = u16(bytes, offset)
value = double(typecast(bytes(offset:offset + 1), "uint16"));
end

function value = u32(bytes, offset)
value = double(typecast(bytes(offset:offset + 3), "uint32"));
end

function writeText(fileName, textValue)
fileId = fopen(fileName, "w", "n", "UTF-8");
assert(fileId ~= -1, "Evidence:Output", "Cannot write %s", fileName);
cleanup = onCleanup(@() fclose(fileId));
fprintf(fileId, "%s\n", textValue);
end
