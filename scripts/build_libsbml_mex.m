function build_libsbml_mex(repoDir, prefix, outDir, libVersion, plat, prebuiltDir)
% Compile the libSBML MATLAB interface against the static libraries, test it and pack a ZIP.
%
%   build_libsbml_mex(repoDir, prefix, outDir, libVersion, plat)
%
% repoDir     root of this repository (third_party/libsbml holds the sources)
% prefix      install prefix of build_libsbml_libs.sh; <prefix>/libs.env names the static libraries
% outDir      output folder; the ZIP is written to <outDir>/dist
% libVersion  libSBML version, used in the ZIP name
% plat        platform label of the ZIP name, for example linux-x86_64
% prebuiltDir optional; folder with TranslateSBML.<mexext> and OutputSBML.<mexext> compiled
%             elsewhere (the Linux container), which are then tested and packed without calling mex
%
% The ZIP libsbmlmex-<version>-<plat>.zip holds the package folder +raven_sbml with
% TranslateSBML.<mexext> and OutputSBML.<mexext> (called as raven_sbml.TranslateSBML and
% raven_sbml.OutputSBML) and, in +raven_sbml/private, the MATLAB files that the compiled files call
% by name, and the public functions raven_sbml.getStructureFieldnames and raven_sbml.getDefaultValues
% (forwarders to two of those files). A library of the same name elsewhere on the MATLAB path is therefore never called. The
% licence texts and VERSION.txt sit next to the package folder. The files are loaded in a clean
% folder, import and export a small model with the Flux Balance Constraints package, and report
% their libSBML version before they are packed.

binding = fullfile(repoDir, 'third_party', 'libsbml', 'src', 'bindings', 'matlab');
work = fullfile(outDir, 'work', 'libsbml');
distDir = fullfile(outDir, 'dist');
if isfolder(work), rmdir(work, 's'); end
mkdir(work); mkdir(distDir);
ext = mexext;
fprintf('MATLAB %s, %s, mex extension %s\n', version, computer('arch'), ext);
entries = {'TranslateSBML', 'OutputSBML'};

if nargin >= 6 && ~isempty(prebuiltDir)
    for k = 1:numel(entries)
        src = fullfile(prebuiltDir, [entries{k} '.' ext]);
        assert(isfile(src), 'no prebuilt file %s', src);
        copyfile(src, work);
    end
    fprintf('using the prebuilt files in %s\n', prebuiltDir);
else
    libs = readEnv(fullfile(prefix, 'libs.env'));
    common = cellfun(@(f) fullfile(binding, f), ...
        {'ModelDetails.cpp', 'StructureFields.cpp', 'CommonFunctions.cpp', 'Filenames.cpp', 'InputOutput.cpp'}, 'UniformOutput', false);
    for k = 1:numel(entries)
        if ispc
            flags = {'COMPFLAGS="$COMPFLAGS /std:c++17"'};
        elseif ismac
            flags = {'CXXFLAGS="$CXXFLAGS -std=c++17 -mmacosx-version-min=13.4"', 'LDFLAGS="$LDFLAGS -mmacosx-version-min=13.4"'};
        else
            flags = {'CXXFLAGS="$CXXFLAGS -std=c++17"'};
        end
        args = [{fullfile(binding, [entries{k} '.cpp'])}, common, ...
            {'-DUSE_UTF8STRING', '-DLIBSBML_STATIC', ['-I' fullfile(prefix, 'include')], '-output', entries{k}, '-outdir', work, ...
             libs.SBML_LIB, libs.EXPAT_LIB, libs.ZLIB_LIB}, flags];
        fprintf('mex %s\n', strjoin(args, ' '));
        mex(args{:});
    end
end
for k = 1:numel(entries)
    assert(isfile(fullfile(work, [entries{k} '.' ext])), 'the build made no %s.%s', entries{k}, ext);
end

% the files that the compiled interface calls by name (see third_party/libsbml/.../*.m); the other
% files of the upstream folder (installSBML, isEnabled, ...) are not needed
helpers = {'addLevelVersion.m', 'applyUserValidation.m', 'CheckAndConvert.m', 'ConvertFormulaToMathML.m', ...
           'getDefaultValues.m', 'getStructure.m', 'getStructureEnum.m', 'getStructureFieldnames.m', ...
           'getValueType.m', 'isoctave.m', 'isSBML_Model.m'};
licences = {fullfile(repoDir, 'third_party', 'libsbml', 'LICENSE.txt'), fullfile(repoDir, 'third_party', 'libsbml', 'COPYING.txt'), ...
            fullfile(repoDir, 'third_party', 'expat', 'COPYING'), fullfile(repoDir, 'third_party', 'zlib', 'LICENSE')};
licNames = {'LICENSE-libSBML.txt', 'COPYING-libSBML.txt', 'COPYING-Expat.txt', 'LICENSE-zlib.txt'};
versionFile = fullfile(repoDir, 'third_party', 'libsbml', 'VERSION.txt');

% test from a clean folder
test = fullfile(work, 'test');
mkdir(test);
copyBundle(test, work, binding, helpers, entries, ext);
testLibsbml(test, fullfile(repoDir, 'tests', 'libsbml', 'minimal.xml'), libVersion);

% pack
pack = fullfile(work, 'pack');
mkdir(pack);
copyBundle(pack, work, binding, helpers, entries, ext);
for k = 1:numel(licences)
    assert(isfile(licences{k}), 'licence file %s not found', licences{k});
    copyfile(licences{k}, fullfile(pack, licNames{k}));
end
copyfile(versionFile, pack);
zipName = sprintf('libsbmlmex-%s-%s.zip', libVersion, plat);
zipPath = fullfile(distDir, zipName);
if isfile(zipPath), delete(zipPath); end
zip(zipPath, '*', pack);
fprintf('wrote %s\n', zipPath);
end

function copyBundle(dest, work, binding, helpers, entries, ext)
pkg = fullfile(dest, '+raven_sbml');
priv = fullfile(pkg, 'private');
mkdir(pkg); mkdir(priv);
for k = 1:numel(entries), copyfile(fullfile(work, [entries{k} '.' ext]), pkg); end
for k = 1:numel(helpers)
    assert(isfile(fullfile(binding, helpers{k})), 'helper %s not found', helpers{k});
    copyfile(fullfile(binding, helpers{k}), priv);
end
% RAVEN's exportModel builds the blank SBML structure with these two helpers; the forwarders make
% them callable as raven_sbml.<name> (inside the forwarder the name resolves to the private file)
for name = {'getStructureFieldnames', 'getDefaultValues'}
    fid = fopen(fullfile(pkg, [name{1} '.m']), 'w');
    fprintf(fid, ['function varargout = %s(varargin)\n' ...
        '%% Public entry to the helper of the same name in the private folder of this package.\n' ...
        '[varargout{1:max(nargout,1)}] = %s(varargin{:});\nend\n'], name{1}, name{1});
    fclose(fid);
end
end

function testLibsbml(folder, xmlFile, libVersion)
% Run in a fresh folder so that only the copied files are used.
old = cd(folder);
cleanup = onCleanup(@() cd(old));
restoredefaultpath; rehash; clear functions; clear mex; %#ok<CLMEX>
addpath(folder);
m = raven_sbml.TranslateSBML(xmlFile);
assert(numel(m.species) == 2 && numel(m.reaction) == 1, 'import gave %d species and %d reactions', numel(m.species), numel(m.reaction));
out = [tempname '.xml'];
raven_sbml.OutputSBML(m, out);
m2 = raven_sbml.TranslateSBML(out);
delete(out);
assert(numel(m2.species) == 2 && numel(m2.reaction) == 1, 're-import after export failed');
fields = raven_sbml.getStructureFieldnames('model', 3, 1, {'fbc'}, 2);
values = raven_sbml.getDefaultValues('model', 3, 1, {'fbc'}, 2);
assert(any(strcmp(fields, 'species')) && numel(values) == numel(fields), 'the forwarders of the structure helpers failed');
info = raven_sbml.OutputSBML;
assert(startsWith(info.libSBML_version_string, libVersion), 'libSBML reports %s, expected %s', info.libSBML_version_string, libVersion);
fprintf('libSBML %s: import and export of the test model passed, from %s\n', info.libSBML_version_string, which('raven_sbml.TranslateSBML'));
end

function env = readEnv(file)
% libs.env holds NAME=value lines.
env = struct();
for line = reshape(string(splitlines(fileread(file))), 1, [])
    t = split(strtrim(line), '=');
    if numel(t) >= 2, env.(t(1)) = char(strjoin(t(2:end), '=')); end
end
end
