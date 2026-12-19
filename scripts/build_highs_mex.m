function build_highs_mex(srcDir, highsDir, prefix, outDir, libVersion, plat, prebuiltDir)
% Compile the MATLAB interface of HiGHS (HiGHSMEX) against the static library, test it and pack a ZIP.
%
%   build_highs_mex(srcDir, highsDir, prefix, outDir, libVersion, plat)
%
% srcDir      checkout of the HiGHSMEX sources
% highsDir    unpacked HiGHS source tree (for the licence texts)
% prefix      install prefix of the static HiGHS library: include/highs and lib below it
% outDir      output folder; the ZIP is written to <outDir>/dist
% libVersion  HiGHS version, used in the ZIP name
% plat        platform label of the ZIP name, for example linux-x86_64
% prebuiltDir optional; folder that holds highsmex.<mexext> already compiled elsewhere (the Linux
%             container), which is then tested and packed without calling mex
%
% The ZIP highsmex-<version>-<plat>.zip holds the compiled interface, the wrapper callhighs.m that
% is the only supported entry point, its helpers and the licence texts. The compiled file is loaded
% and solves a small LP and a small MILP before it is packed.

incDir = fullfile(prefix, 'include', 'highs');
libDir = fullfile(prefix, 'lib');
if ~isfolder(libDir) && isfolder(fullfile(prefix, 'lib64')), libDir = fullfile(prefix, 'lib64'); end
work = fullfile(outDir, 'work', 'highs');
distDir = fullfile(outDir, 'dist');
if isfolder(work), rmdir(work, 's'); end
mkdir(work); mkdir(distDir);
ext = mexext;
fprintf('MATLAB %s, %s, mex extension %s\n', version, computer('arch'), ext);

mexFile = fullfile(work, ['highsmex.' ext]);
if nargin >= 7 && ~isempty(prebuiltDir)
    prebuilt = fullfile(prebuiltDir, ['highsmex.' ext]);
    assert(isfile(prebuilt), 'no prebuilt file %s', prebuilt);
    copyfile(prebuilt, mexFile);
    fprintf('using the prebuilt file %s\n', prebuilt);
else
    lib = findStatic(libDir, 'highs');
    % the C++ MEX API of the interface needs C++17 or later; the same standard is used by upstream
    if ispc
        std = {'COMPFLAGS="$COMPFLAGS /std:c++20"'};
    elseif ismac
        std = {'CXXFLAGS="$CXXFLAGS -std=c++20 -mmacosx-version-min=13.4"', 'LDFLAGS="$LDFLAGS -mmacosx-version-min=13.4"'};
    else
        std = {'CXXFLAGS="$CXXFLAGS -std=c++20"', 'LDFLAGS="$LDFLAGS -static-libstdc++ -static-libgcc"'};
    end
    args = [{fullfile(srcDir, 'highsmex.cpp'), '-R2018a', ['-I' incDir], '-output', 'highsmex', '-outdir', work, lib}, std];
    fprintf('mex %s\n', strjoin(args, ' '));
    mex(args{:});
end
assert(isfile(mexFile), 'the build made no %s', mexFile);

wrapper = {'callhighs.m', 'highsoptset.m', 'verHiGHSMEX.m'};
licences = {fullfile(srcDir, 'LICENSE'), fullfile(highsDir, 'LICENSE.txt'), fullfile(highsDir, 'THIRD_PARTY_NOTICES.md')};

% test the compiled file from a clean folder, with the wrapper next to it
test = fullfile(work, 'test');
mkdir(test);
copyfile(mexFile, test);
for k = 1:numel(wrapper), copyfile(fullfile(srcDir, wrapper{k}), test); end
testHighs(test);

% pack
pack = fullfile(work, 'pack');
mkdir(pack);
copyfile(mexFile, pack);
for k = 1:numel(wrapper), copyfile(fullfile(srcDir, wrapper{k}), pack); end
for k = 1:numel(licences)
    assert(isfile(licences{k}), 'licence file %s not found', licences{k});
    copyfile(licences{k}, pack);
end
% the HiGHS licence keeps its own name next to the one of the interface
movefile(fullfile(pack, 'LICENSE.txt'), fullfile(pack, 'LICENSE-HiGHS.txt'));
zipName = sprintf('highsmex-%s-%s.zip', libVersion, plat);
zipPath = fullfile(distDir, zipName);
if isfile(zipPath), delete(zipPath); end
zip(zipPath, '*', pack);
fprintf('wrote %s\n', zipPath);
end

function testHighs(folder)
% Run in a fresh folder so that only the copied files are used.
old = cd(folder);
cleanup = onCleanup(@() cd(old));
clear mex; %#ok<CLMEX>
addpath(folder);
% max x + y subject to x + 2y <= 4 and 3x + y <= 6, x,y >= 0
c = [-1; -1]; A = sparse([1 2; 3 1]); L = [-Inf; -Inf]; U = [4; 6]; l = [0; 0]; u = [Inf; Inf];
opts = struct('output_flag', false);
[sol, info] = callhighs(c, A, L, U, l, u, [], [], opts);
f1 = c' * sol.col_value;
assert(abs(f1 + 2.8) < 1e-7 && info.primal_solution_status == 2, 'HiGHS LP gave %g', f1);
[sol, info] = callhighs(c, A, L, U, l, u, [], ["i"; "i"], opts); %#ok<ASGLU>
f2 = c' * sol.col_value;
assert(abs(f2 + 2) < 1e-7, 'HiGHS MILP gave %g', f2);
fprintf('HiGHS %s: LP %.6g and MILP %.6g, from %s\n', callhighs("ver"), f1, f2, which('highsmex'));
end

function lib = findStatic(libDir, name)
% Static library file of the given base name.
for pat = {['lib' name '.a'], [name '.lib'], ['lib' name '.lib']}
    d = dir(fullfile(libDir, pat{1}));
    if ~isempty(d), lib = fullfile(d(1).folder, d(1).name); return; end
end
error('no static library for %s in %s (found: %s)', name, libDir, strjoin({dir(libDir).name}, ', '));
end
