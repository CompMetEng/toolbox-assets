function build_solver_mex(solver, srcDir, prefix, outDir, libVersion, plat, prebuiltDir)
% Compile one MATLAB solver interface against static libraries, test it and pack a ZIP.
%
%   build_solver_mex(solver, srcDir, prefix, outDir, libVersion, plat)
%
% solver   'glpk' (glpkmex, library GLPK) or 'scip' (MatlabSCIPInterface, library SCIP)
% srcDir   checkout of the interface sources (glpkmex or MatlabSCIPInterface)
% prefix   install prefix of the static library: include/ and lib/ below it
% outDir   output folder; the ZIP is written to <outDir>/dist
% libVersion  upstream version of the library, used in the ZIP name
% plat     platform label of the ZIP name, for example linux-x86_64
% prebuiltDir  optional; folder that holds the MEX file already compiled elsewhere (the Linux
%          container), which is then tested and packed without calling mex
%
% The ZIP <solver>mex-<version>-<plat>.zip holds the compiled interface in the form that the
% MATLAB wrapper (glpk.m or scip.m) calls, the wrapper itself and the licence texts. The
% compiled file is loaded and solves a small LP and a small MILP before it is packed (SCIP reports
% exit flag 11, solved to optimality).

solver = char(solver);
assert(any(strcmp(solver, {'glpk', 'scip'})), 'unknown solver %s', solver);
incDir = fullfile(prefix, 'include');
libDir = fullfile(prefix, 'lib');
if ~isfolder(libDir) && isfolder(fullfile(prefix, 'lib64')), libDir = fullfile(prefix, 'lib64'); end
work = fullfile(outDir, 'work', solver);
distDir = fullfile(outDir, 'dist');
if isfolder(work), rmdir(work, 's'); end
mkdir(work); mkdir(distDir);
ext = mexext;
fprintf('MATLAB %s, %s, mex extension %s\n', version, computer('arch'), ext);

switch solver
    case 'glpk'
        lib = findStatic(libDir, {'glpk'});
        src = fullfile(srcDir, 'glpkcc.cpp');
        % glpkcc.cpp includes lpx.h and lpx.c from its own folder
        args = {'-largeArrayDims', ['-I' incDir], ['-I' srcDir], '-output', 'glpkcc', '-outdir', work, src, lib{:}};
        wrapper = {fullfile(srcDir, 'glpk.m')};
        licences = {fullfile(srcDir, 'COPYING')};
        defs = {};
    case 'scip'
        % SCIP is linked statically with SoPlex as its LP solver
        lib = findStatic(libDir, {'scip', 'soplex'});
        s = fullfile(srcDir, 'Source', 'scip');
        files = {'scipmex.cpp', 'scipeventmex.cpp', 'scipnlmex.cpp'};
        files = fullfile(s, files);
        % the interface sources stop with #error unless the compile line defines the MATLAB release and
        % the interface version (the install script of the interface passes the same two definitions)
        defs = {['-DML_VER=' strrep(strrep(ver('matlab').Release, '(', ''), ')', '')], '-DOPTI_VER=3.00'};
        if ispc, defs{end + 1} = '-DSCIP_STATIC_LIB'; end
        % the Ctrl-C handling of the interface calls utIsInterruptPending and utSetInterruptPending,
        % which MATLAB provides in its ut library
        if ispc
            utFile = fullfile(matlabroot, 'extern', 'lib', 'win64', 'microsoft', 'libut.lib');
            assert(isfile(utFile), 'MATLAB library %s not found', utFile);
            utLib = {utFile};
        else
            utLib = {['-L' fullfile(matlabroot, 'bin', computer('arch'))], '-lut'};
        end
        args = [{'-largeArrayDims', ['-I' incDir], ['-I' fullfile(s, 'Include')], '-output', 'scip', '-outdir', work}, defs, files, lib, utLib];
        wrapper = {fullfile(srcDir, 'Source', 'scip.m'), fullfile(srcDir, 'Source', 'scipvar.m')};
        licences = {fullfile(srcDir, 'LICENSE'), fullfile(prefix, 'share', 'LICENSE-SCIP.txt'), fullfile(prefix, 'share', 'LICENSE-SoPlex.txt')};
end
mexName = 'scip';
if strcmp(solver, 'glpk'), mexName = 'glpkcc'; end
mexFile = fullfile(work, [mexName '.' ext]);
if nargin >= 7 && ~isempty(prebuiltDir)
    prebuilt = fullfile(prebuiltDir, [mexName '.' ext]);
    assert(isfile(prebuilt), 'no prebuilt file %s', prebuilt);
    copyfile(prebuilt, mexFile);
    fprintf('using the prebuilt file %s\n', prebuilt);
else
    fprintf('mex %s\n', strjoin(args, ' '));
    mex(args{:});
end
assert(isfile(mexFile), 'the build made no %s', mexFile);

% test the compiled file from a clean path, with the wrapper next to it
test = fullfile(work, 'test');
mkdir(test);
copyfile(mexFile, test);
for k = 1:numel(wrapper), copyfile(wrapper{k}, test); end
testSolver(solver, test);

% pack
pack = fullfile(work, 'pack');
mkdir(pack);
copyfile(mexFile, pack);
for k = 1:numel(wrapper), copyfile(wrapper{k}, pack); end
for k = 1:numel(licences)
    if isfile(licences{k}), copyfile(licences{k}, pack); end
end
assert(isfile(licences{1}), 'licence file %s not found', licences{1});
zipName = sprintf('%smex-%s-%s.zip', solver, libVersion, plat);
zipPath = fullfile(distDir, zipName);
if isfile(zipPath), delete(zipPath); end
zip(zipPath, '*', pack);
fprintf('wrote %s\n', zipPath);
end

function testSolver(solver, folder)
% Run in a fresh folder so that only the copied files are used.
old = cd(folder);
cleanup = onCleanup(@() cd(old));
clear mex; %#ok<CLMEX>
addpath(folder);
% max x + y subject to x + 2y <= 4 and 3x + y <= 6, x,y >= 0
c = [-1; -1]; A = [1 2; 3 1]; b = [4; 6];
switch solver
    case 'glpk'
        param = struct('msglev', 0);
        [~, f1, status] = glpk(c, A, b, [0; 0], [], 'UU', 'CC', 1, param);
        assert(status == 5 && abs(f1 + 2.8) < 1e-9, 'GLPK LP gave %g, status %d', f1, status);
        [~, f2, status] = glpk(c, A, b, [0; 0], [], 'UU', 'II', 1, param);
        assert(status == 5 && abs(f2 + 2) < 1e-9, 'GLPK MILP gave %g, status %d', f2, status);
        fprintf('GLPK LP %.6g and MILP %.6g, from %s\n', f1, f2, which('glpkcc'));
    case 'scip'
        opts = struct('display', 0);
        [x, f, flag] = scip([], c, sparse(A), [-Inf; -Inf], b, [0; 0], [Inf; Inf], 'cc', [], [], [], [], opts); %#ok<ASGLU>
        assert(flag == 11 && abs(f + 2.8) < 1e-6, 'SCIP LP gave %g, exit flag %d', f, flag);
        [~, f2, flag] = scip([], c, sparse(A), [-Inf; -Inf], b, [0; 0], [Inf; Inf], 'ii', [], [], [], [], opts);
        assert(flag == 11 && abs(f2 + 2) < 1e-6, 'SCIP MILP gave %g, exit flag %d', f2, flag);
        fprintf('SCIP LP %.6g and MILP %.6g, from %s\n', f, f2, which('scip'));
end
end

function lib = findStatic(libDir, names)
% Static library files of the given base names, in the order of names.
lib = cell(1, 0);
for k = 1:numel(names)
    hit = [];
    for pat = {['lib' names{k} '.a'], [names{k} '.lib'], ['lib' names{k} '.lib']}
        d = dir(fullfile(libDir, pat{1}));
        if ~isempty(d), hit = d(1); break; end
    end
    assert(~isempty(hit), 'no static library for %s in %s (found: %s)', names{k}, libDir, strjoin({dir(libDir).name}, ', '));
    lib{end + 1} = fullfile(hit.folder, hit.name); %#ok<AGROW>
end
end
