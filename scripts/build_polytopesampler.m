function result = build_polytopesampler(sourceDir, outDir, version, openmpMode, prebuiltDir)
% build_polytopesampler  Compile the PolytopeSampler mex solver on this platform and pack the bundle.
%
%   result = build_polytopesampler(sourceDir, outDir, version, openmpMode, prebuiltDir)
%
% Compiles the C++ solver in <sourceDir>/solver
% with the mex compiler that MATLAB has selected, checks that every compiled
% file loads and answers the commands of the solver, and writes the bundle ZIP
% files that downloadPolytopeSolver of RAVEN expects:
%
%   polytopesampler-<version>-<platform>.zip          serial build (every platform)
%   polytopesampler-openmp-<version>-<platform>.zip   OpenMP build (Linux x86_64 with g++ only)
%
% sourceDir   : folder made by scripts/prepare_polytope_source.py (solver/ and LICENSE)
% outDir      : output folder; it gets work/<serial|openmp>/ (mex files) and dist/ (ZIPs, bundles-<platform>.json)
% version     : content of the VERSION file and part of the asset names, for example 'f85505c-2'
% openmpMode  : 'auto' (default: build OpenMP where it is supported), 'on' (error if it cannot be built) or 'off'
% prebuiltDir : optional (Linux x86_64 only); a folder with serial/ and openmp/ subfolders of compiled mex files
%               and a file compiler.txt (written by build_polytopesampler_linux_manylinux.sh). Nothing is
%               compiled then: the files are loaded, tested and packed like the files that this script builds.
%
% Platforms (computer('arch')): glnxa64 -> linux-x86_64, maca64 -> macos-arm64,
% maci64 -> macos-x86_64, win64 -> windows-x86_64.
%
% Files per bundle (the SIMD length is 0, 1 or 4, see MexSolver.solverName):
%   x86_64 (Linux, Windows, Intel macOS): PackedChol{0,1,4}.<ext> (AVX2 and FMA), PackedChol{0,1,4}SSE.<ext> (no AVX), cpuInfo.<ext>
%   Apple silicon: PackedChol{0,1,4}arm.<ext>; no AVX, the lanes are plain C++ arrays (the code has no NEON path), no cpuInfo
% plus VERSION, LICENSE, COPYING-qd and README.txt.

if nargin < 3 || isempty(version), version = 'f85505c-2'; end
if nargin < 4 || isempty(openmpMode), openmpMode = 'auto'; end
assert(ismember(openmpMode, {'auto', 'on', 'off'}), 'openmpMode must be auto, on or off');
if nargin < 5, prebuiltDir = ''; end
sourceDir = char(sourceDir); outDir = char(outDir); version = char(version); prebuiltDir = char(prebuiltDir);
prebuilt = ~isempty(prebuiltDir);

pkg = sourceDir;
S = fullfile(sourceDir, 'solver');
Q = fullfile(S, 'qd');
assert(isfile(fullfile(S, 'PackedChol.cpp')), 'no solver source in %s', S);
ext = mexext;

% ---- platform and compiler
arch = computer('arch');
switch arch
    case 'glnxa64'
        plat = 'linux-x86_64'; platText = 'Linux x86_64'; isArm = false;
        [st, m] = system('uname -m');
        assert(st == 0 && isempty(regexp(strtrim(m), '^(aarch64|arm)', 'once')), 'Linux on ARM is not supported');
    case 'maca64'
        plat = 'macos-arm64'; platText = 'macOS on Apple silicon (arm64)'; isArm = true;
    case 'maci64'
        plat = 'macos-x86_64'; platText = 'macOS on Intel processors (x86_64)'; isArm = false;
    case 'win64'
        plat = 'windows-x86_64'; platText = 'Windows x86_64'; isArm = false;
    otherwise
        error('unsupported platform %s', arch);
end
if prebuilt
    assert(strcmp(plat, 'linux-x86_64'), 'prebuiltDir is for Linux x86_64 only');
    family = 'gnu';
    compilerText = strtrim(fileread(fullfile(prebuiltDir, 'compiler.txt')));
    fprintf('platform %s, mexext %s, prebuilt files in %s (%s)\n', plat, ext, prebuiltDir, compilerText);
else
    cc = mex.getCompilerConfigurations('C++', 'Selected');
    if isempty(cc)
        error('no C++ compiler is selected for mex (mex -setup C++)');
    end
    sn = lower(cc.ShortName);
    if contains(sn, 'msvcpp')
        family = 'msvc';
    elseif contains(sn, 'clang')
        family = 'clang';
    elseif contains(sn, 'g++') || contains(sn, 'mingw')
        family = 'gnu';
    else
        error('unsupported mex compiler %s (%s); the build knows g++, MinGW, Clang++ and MSVC', cc.ShortName, cc.Name);
    end
    compilerText = sprintf('%s %s', cc.Name, cc.Version);
    fprintf('platform %s, mexext %s, compiler %s (%s), ShortName %s\n', plat, ext, compilerText, cc.Location, cc.ShortName);
end

% OpenMP: only the Linux x86_64 bundle is defined by downloadPolytopeSolver, and only with g++
canOmp = strcmp(plat, 'linux-x86_64') && strcmp(family, 'gnu');
switch openmpMode
    case 'on'
        assert(canOmp, 'the OpenMP build is defined for Linux x86_64 with g++ only');
        kinds = {'serial', 'openmp'};
    case 'auto'
        kinds = [{'serial'}, repmat({'openmp'}, 1, canOmp)];
    otherwise
        kinds = {'serial'};
end
if prebuilt
    % only the kinds that the prebuilt folder holds
    present = cellfun(@(k) isfolder(fullfile(prebuiltDir, k)), kinds);
    assert(present(1) && (all(present) || ~strcmp(openmpMode, 'on')), 'the folder %s lacks the %s files', prebuiltDir, strjoin(kinds(~present), ' and '));
    kinds = kinds(present);
end

% ---- flags (the Linux values are those of the bundles polytopesampler-f85505c-1)
switch family
    case 'gnu',   optim = '-O2 -DNDEBUG -fno-predictive-commoning'; avxFlag = '-mavx2 -mfma'; ompFlag = '-fopenmp';
    case 'clang', optim = '-O2 -DNDEBUG';                           avxFlag = '-mavx2 -mfma'; ompFlag = '';
    case 'msvc',  optim = '/O2';                                    avxFlag = '/arch:AVX2';   ompFlag = '';
end
if strcmp(plat, 'macos-x86_64')
    % On Intel macOS the files with the AVX2 names are built without AVX2 instructions, like the SSE
    % files: the AVX2 build crashed on heap memory that macOS does not align to 32 bytes. cpuInfo
    % then picks either file and both are safe.
    avxFlag = '';
end
if isArm
    variants = struct('suffix', {'arm'}, 'arch', {''}, 'text', {'no SIMD flags (Apple silicon)'});
else
    variants = struct('suffix', {'', 'SSE'}, 'arch', {avxFlag, ''}, 'text', {['AVX2 and FMA (' avxFlag ')'], 'SSE only'});
end
lanes = [0 1 4];
srcFiles = {fullfile(S, 'PackedChol.cpp'), fullfile(Q, 'util.cc'), fullfile(Q, 'bits.cc'), fullfile(Q, 'dd_real.cc'), ...
    fullfile(Q, 'dd_const.cc'), fullfile(Q, 'qd_real.cc'), fullfile(Q, 'qd_const.cc')};
srcList = strjoin(cellfun(@(f) ['"' f '"'], srcFiles, 'UniformOutput', false), ' ');

workRoot = fullfile(outDir, 'work'); distDir = fullfile(outDir, 'dist');
for d = {workRoot, distDir}
    if ~isfolder(d{1}), mkdir(d{1}); end
end
hasAvx2 = true;
result = struct('kind', {}, 'file', {}, 'bytes', {}, 'members', {}, 'platform', {}, 'compiler', {}, 'flags', {});

for kind = kinds
    kind = kind{1}; omp = strcmp(kind, 'openmp'); %#ok<FXSET>
    out = fullfile(workRoot, kind);
    if isfolder(out), rmdir(out, 's'); end
    mkdir(out);
    if prebuilt, copyfile(fullfile(prebuiltDir, kind, ['*.' ext]), out); end
    names = {};
    flagText = optim;
    if omp, flagText = [flagText ' ' ompFlag]; end
    if ~isArm && ~prebuilt
        % the feature detection (cpuInfo) chooses between the AVX2 and the SSE file at run time
        run_mex(sprintf('mex -R2018a -silent -output "%s" "%s"', fullfile(out, 'cpuInfo'), fullfile(S, 'FeatureDetector', 'cpuInfo.cpp')));
    end
    for v = variants
        for k = lanes
            name = sprintf('PackedChol%d%s', k, v.suffix);
            switch family
                case 'msvc'
                    flags = sprintf('COMPFLAGS="$COMPFLAGS %s %s"', optim, v.arch);
                otherwise
                    cxxflags = strtrim(['$CXXFLAGS ' v.arch ' ' ifOmp(omp, ompFlag)]);
                    flags = sprintf('CXXOPTIMFLAGS="%s" CXXFLAGS="%s"', optim, cxxflags);
                    if omp
                        flags = [flags sprintf(' LDFLAGS="$LDFLAGS %s"', ompFlag)]; %#ok<AGROW>
                    end
            end
            if ~prebuilt
                cmd = sprintf('mex -R2018a -silent -DSIMD_LEN=%d -I"%s" %s -output "%s" %s', k, S, flags, fullfile(out, name), srcList);
                run_mex(cmd);
            end
            assert(isfile(fullfile(out, [name '.' ext])), 'the compiler produced no %s.%s', name, ext);
            names{end+1} = name; %#ok<AGROW>
        end
    end

    % ---- check that the files load and answer the commands (hasOpenMP, setThreads, getThreads)
    if ~isArm
        info = smoke_cpuinfo(out);
        hasAvx2 = info.AVX2 && info.OS_AVX && info.FMA;
        fprintf('cpuInfo: AVX2 %d, FMA %d, OS_AVX %d\n', info.AVX2, info.FMA, info.OS_AVX);
    end
    smoke_solvers(out, names, omp, hasAvx2);

    % ---- bundle
    if omp
        asset = sprintf('polytopesampler-openmp-%s-%s.zip', version, plat); kindText = 'OpenMP';
    else
        asset = sprintf('polytopesampler-%s-%s.zip', version, plat); kindText = 'serial';
    end
    files = cellfun(@(n) [n '.' ext], sort(names), 'UniformOutput', false);
    if ~isArm, files = [files, {['cpuInfo.' ext]}]; end
    stage = fullfile(outDir, ['stage_' kind]);
    if isfolder(stage), rmdir(stage, 's'); end
    mkdir(stage);
    for f = files, copyfile(fullfile(out, f{1}), fullfile(stage, f{1})); end
    write_text(fullfile(stage, 'VERSION'), [version newline]);
    copyfile(fullfile(pkg, 'LICENSE'), fullfile(stage, 'LICENSE'));
    copyfile(fullfile(Q, 'COPYING'), fullfile(stage, 'COPYING-qd'));
    write_text(fullfile(stage, 'README.txt'), readme_text(kindText, platText, version, compilerText, flagText, variants, prebuilt));
    members = [files, {'VERSION', 'LICENSE', 'COPYING-qd', 'README.txt'}];
    zipPath = fullfile(distDir, asset);
    if isfile(zipPath), delete(zipPath); end
    zip(zipPath, members, stage);
    rmdir(stage, 's');

    % the ZIP must unpack to exactly these files at the top level
    chk = tempname; unzip(zipPath, chk);
    got = dir(chk); got = sort({got(~[got.isdir]).name});
    assert(isequal(got, sort(members)), 'the ZIP %s holds %s, not %s', asset, strjoin(got, ' '), strjoin(sort(members), ' '));
    assert(strcmp(strtrim(fileread(fullfile(chk, 'VERSION'))), version));
    rmdir(chk, 's');
    d = dir(zipPath);
    fprintf('bundle %s: %d bytes, members: %s\n', asset, d.bytes, strjoin(members, ' '));
    result(end+1) = struct('kind', kind, 'file', asset, 'bytes', d.bytes, 'members', {members}, 'platform', plat, ...
        'compiler', compilerText, 'flags', flagText); %#ok<AGROW>
end
write_text(fullfile(distDir, ['bundles-' plat '.json']), [jsonencode(result, 'PrettyPrint', true) newline]);
end

% -------------------------------------------------------------------------
function s = ifOmp(omp, flag)
if omp, s = flag; else, s = ''; end
end

function run_mex(cmd)
fprintf('%s\n', cmd);
eval(cmd);
end

function write_text(file, txt)
fid = fopen(file, 'w'); assert(fid > 0, 'cannot write %s', file);
fwrite(fid, txt, 'char'); fclose(fid);
end

function info = smoke_cpuinfo(dir_)
clear mex
p = path; c = onCleanup(@() path(p));
addpath(dir_);
assert(exist('cpuInfo', 'file') == 3, 'cpuInfo is not found as a mex file in %s', dir_);
info = cpuInfo();
end

function smoke_solvers(dir_, names, omp, hasAvx2)
% every compiled file loads, factorises a small matrix and gives the expected answers to the thread commands
clear mex
p = path; c = onCleanup(@() path(p));
addpath(dir_);
rng(1);
n = 60; A = sprandn(30, n, 0.2) + [speye(30) sparse(30, 30)];
for i = 1:numel(names)
    name = names{i};
    isAvx = ~endsWith(name, 'SSE') && ~endsWith(name, 'arm') && ~contains(name, 'native');
    if isAvx && ~hasAvx2
        fprintf('smoke %s: skipped, this processor has no AVX2\n', name);
        continue
    end
    assert(exist(name, 'file') == 3, '%s is not found as a mex file', name);
    k = sscanf(name, 'PackedChol%d');
    f = str2func(name);
    uid = f('init', uint64(123), A);
    f('setAccuracyTarget', uid, 1e-2);
    if k == 0, w = ones(n, 1); else, w = ones(k, n); end
    acc = f('decompose', uid, w);
    assert(all(isfinite(acc(:))), '%s: decompose returned a non-finite accuracy', name);
    hasOmp = f('hasOpenMP', uid);
    f('setThreads', uid, 3);
    nt = f('getThreads', uid);
    f('delete', uid);
    assert(logical(hasOmp) == omp, '%s: hasOpenMP is %d, expected %d', name, hasOmp, omp);
    if omp
        assert(nt == min(3, max(k, 1)), '%s: getThreads gave %d after setThreads(3)', name, nt);
    else
        assert(nt == 1, '%s: the serial build reports %d threads', name, nt);
    end
    fprintf('smoke %s: loads, decompose ok, hasOpenMP %d, getThreads %d after setThreads(3)\n', name, hasOmp, nt);
end
end

function txt = readme_text(kindText, platText, version, compilerText, flagText, variants, prebuilt)
how = 'through the MATLAB mex interface';
if prebuilt, how = 'with the compiler and linker flags of the MATLAB mex interface'; end
vtext = strjoin({variants.text}, '; ');
txt = sprintf(['PolytopeSampler solver, %s build for %s, version %s\n\n' ...
    'Compiled mex solver of the PolytopeSampler package (constrained Riemannian Hamiltonian\n' ...
    'Monte Carlo; https://github.com/ConstrainedSampler/PolytopeSamplerMatlab, commit f85505c,\n' ...
    'GNU General Public License v3, see LICENSE). The double-double arithmetic is the QD\n' ...
    'library (see COPYING-qd).\n\n' ...
    'The C++ source of these files is the upstream source in third_party/PolytopeSamplerMatlab\n' ...
    'of https://github.com/CompMetEng/toolbox-assets with the patch in polytope-solver there\n' ...
    '(the changes made for RAVEN); scripts/prepare_polytope_source.py assembles it.\n\n' ...
    'Built with %s %s, flags %s; SIMD variants: %s.\n'], ...
    kindText, platText, version, compilerText, how, flagText, vtext);
end
