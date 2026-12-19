function make_reference(binDir, outFile)
% make_reference  Run the mex solver of the PolytopeSampler on small test systems and save inputs and outputs.
%
%   make_reference(binDir, outFile)
%
% binDir  : folder with the mex files PackedChol{0,1,4}[SSE] and cpuInfo (a solver bundle)
% outFile : MAT-file (version 7) that test_polytope_library.py reads
%
% For each lane count k in {0, 1, 4} and each case the script initialises the solver with seed
% 123, sets the accuracy target, decomposes twice with different weights w and records the
% accuracy estimates, logdet, the solution of one right-hand side, the exact leverage score
% complement, diagL, the factor L of lane 0 and of the last lane, and the counts of
% double-double factorisations. Names in the file: v<k>_c<case>_<quantity>[_<round>].
%
% Cases (the weights of lane l are given per case):
%   1  well-conditioned weights, accuracy target 1e-6
%   2  condition number 1e14, 1e12 and 1e10 in lanes 1 to 3, lane 0 well-conditioned, target 1e-6:
%      the ill-conditioned lanes run in double-double precision
%   3  target 0: every lane runs in double-double precision (second decompose takes the other branch)
%   4  larger matrix (60 x 200), condition number 1e12 and below, target 1e-6

clear mex
addpath(binDir);
rng(2026, 'twister');
if exist('cpuInfo', 'file') == 3
    s = cpuInfo();
    useAvx = s.AVX2 && s.OS_AVX && s.FMA;
else
    useAvx = false;
end
cases = struct('m', {15, 15, 15, 60}, 'n', {40, 40, 40, 200}, 'dens', {0.25, 0.25, 0.25, 0.05}, ...
    'target', {1e-6, 1e-6, 0, 1e-6}, 'decades', {0, 14, 14, 12});
data = struct();
data.useAvx = double(useAvx);
data.matlab = version;
lanesList = [0 1 4];
for k = lanesList
    name = sprintf('PackedChol%d', k);
    if ~useAvx, name = [name 'SSE']; end %#ok<AGROW>
    f = str2func(name);
    nl = max(k, 1);
    for c = 1:numel(cases)
        cs = cases(c);
        A = sprandn(cs.m, cs.n, cs.dens) + [speye(cs.m) sparse(cs.m, cs.n - cs.m)];
        pre = sprintf('v%d_c%d_', k, c);
        data.([pre 'A']) = A;
        data.([pre 'target']) = cs.target;
        uid = f('init', uint64(123), A);
        f('setAccuracyTarget', uid, cs.target);
        for round = 1:2
            % weights: lane 0 is benign (a single lane in the second round is not). The other lanes
            % grade the weights of the first m columns, where A has the identity, over d decades, and
            % give the other columns the weight 10^-d, so that A diag(w) A' has a condition number of
            % about 10^d.
            w = zeros(nl, cs.n);
            for l = 1:nl
                if cs.decades == 0 || (l == 1 && ~(nl == 1 && round == 2))
                    w(l, :) = 0.5 + rand(1, cs.n);
                else
                    d = cs.decades - 2 * max(l - 2, 0);
                    w(l, 1:cs.m) = 10 .^ (-d * (randperm(cs.m) - 1) / (cs.m - 1));
                    w(l, cs.m+1:end) = 10 ^ (-d) * (0.5 + rand(1, cs.n - cs.m));
                end
            end
            b = randn(nl, cs.m);
            if k == 0, wk = w(1, :)'; bk = b(1, :)'; else, wk = w; bk = b; end
            sfx = sprintf('_%d', round);
            data.([pre 'w' sfx]) = wk;
            for l = 1:nl
                data.([pre 'log10cond' sfx])(l) = log10(cond(full(A * spdiags(w(l, :)', 0, cs.n, cs.n) * A')));
            end
            data.([pre 'b' sfx]) = bk;
            data.([pre 'acc' sfx]) = f('decompose', uid, wk);
            data.([pre 'logdet' sfx]) = f('logdet', uid);
            data.([pre 'x' sfx]) = f('solve', uid, bk);
            data.([pre 'lsc' sfx]) = f('leverageScoreComplement', uid, 0);
            data.([pre 'diagL' sfx]) = f('diagL', uid);
            data.([pre 'counts' sfx]) = f('getDecomposeCount', uid);
        end
        data.([pre 'L0']) = f('L', uid, 0);
        data.([pre 'Llast']) = f('L', uid, nl - 1);
        f('delete', uid);
    end
end
save(outFile, '-struct', 'data', '-v7');
fprintf('wrote %s (%d variables)\n', outFile, numel(fieldnames(data)));
end
