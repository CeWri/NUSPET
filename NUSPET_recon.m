%% =========================
% Create unique output folder
%% =========================
% Define base directory where all output will be stored
baseOutput = '/home/cewr01@vll.se/CECILIA/Output_data';

% Generate a unique timestamp for this run
timestamp = datestr(now,'yyyymmdd_HHMMSS');

% Create a unique output folder using the timestamp
outFolder = fullfile(baseOutput, ['run_' timestamp]);

% Create the folder if it does not already exist
if ~exist(outFolder,'dir')
    mkdir(outFolder);
end

% Set reconstruction directory base
reconDirBase = outFolder;

% Print output location
fprintf('All output will be saved to:\n%s\n', reconDirBase);

% Root working directory
rootDir = reconDirBase;

% Input data directory (PET list-mode and MR attenuation data)
dataDir = '/home/cewr01@vll.se/CECILIA/DATA/PAT24/';

% Define working directories
workDir      = rootDir;
petDataDir   = fullfile(dataDir, 'list');   % PET list-mode data
attenDataDir = fullfile(dataDir, 'MRAC');   % MR-based attenuation maps

%% =========================
% PARAMETERS
%% =========================
% Number of reconstruction updates (iterations)
nUpdates        = 84;

% Radial field of view (mm)
radialFov       = 300;

% Target parameter (likely for reconstruction convergence)
pTarget         = -40;

% Number of parallel threads for reconstruction
nParallelThreads= 20;

% Output image dimensions
nX = 256; nY = 256; nZ = 89;

%% =========================
% USER CONFIGS
%% =========================
% Create configuration objects for:
% 1. Motion estimation
% 2. Final reconstruction (with PSF)
userConfig_motion = ptbLmUserConfig('TOFOSEM', petDataDir, attenDataDir, workDir);
userConfig_recon  = ptbLmUserConfig('TOFOSEM-PSF', petDataDir, attenDataDir, workDir);

% ----- Motion estimation configuration -----
userConfig_motion.nX = nX; 
userConfig_motion.nY = nY; 
userConfig_motion.nZ = nZ;

userConfig_motion.radialFov = radialFov;
userConfig_motion.pTarget = pTarget;
userConfig_motion.nUpdates = nUpdates;

% Disable live display for speed
userConfig_motion.displayOption = PtbLmLiveReconDisplayOpt.NONE;

% Always reinitialize reconstruction
userConfig_motion.initialisation = PtbLmLiveReconInitEnum.REINITIALIZE;

% Define how reference pose is selected (relative time)
userConfig_motion.regisRefPose = PtbLmSetRegisRefPose.BY_REL_TIME;

% Enable motion correction
userConfig_motion.motionCorrFlag = true;

% ----- Final reconstruction configuration -----
userConfig_recon.nX = nX; 
userConfig_recon.nY = nY; 
userConfig_recon.nZ = nZ;

userConfig_recon.radialFov = radialFov;
userConfig_recon.pTarget = pTarget;
userConfig_recon.nUpdates = nUpdates;

userConfig_recon.displayOption = PtbLmLiveReconDisplayOpt.NONE;
userConfig_recon.initialisation = PtbLmLiveReconInitEnum.REINITIALIZE;

% Post-reconstruction smoothing filters
userConfig_recon.postFilterFWHM = 3;
userConfig_recon.zFilter = 3;

% Same reference pose strategy
userConfig_recon.regisRefPose = PtbLmSetRegisRefPose.BY_REL_TIME;

% Enable motion correction
userConfig_recon.motionCorrFlag = true;

%% =========================
% BLOCK SETUP
%% =========================
% Define time blocks (in seconds) for dynamic acquisition
blockBoundaries = [
    0   120;
    120 240;
    240 360;
    360 3600;
];

% Frame durations for each block
frameDurations = [10;20;30;60];

% Reference durations for motion estimation (shorter early, longer later)
refDurations   = [15;15;15;40];

% Number of blocks
nBlocks = size(blockBoundaries,1);

% Choose the middle block as global reference
midBlock = ceil(nBlocks/2);

fprintf('Using block %d as global reference\n', midBlock);

%% =========================
% STORAGE
%% =========================
% Store reference images for each block
blockRefFrames = cell(nBlocks,1);

% Store transformation matrices for each block
blockTransforms = cell(nBlocks,1);

%% =========================
% STEP 1: MOTION + BLOCK REFERENCES (MID-BLOCK STRATEGY)
%% =========================
% For each block:
% 1. Estimate motion using a reference window centered in the block
% 2. Reconstruct a reference image for global alignment
for b = 1:nBlocks

    blockStart = blockBoundaries(b,1);
    blockStop  = blockBoundaries(b,2);
    
    % Compute midpoint of the block
    blockMid = blockStart + (blockStop - blockStart)/2;
    
    % Use longer reference window for the last (long) block
    if b == nBlocks
        actualRefDur = 120; 
    else
        actualRefDur = refDurations(b);
    end
    
    % Center reference window around midpoint
    refStartAbs = blockMid - (actualRefDur / 2);
    
    % Ensure reference window stays within block limits
    refStartAbs = max(refStartAbs, blockStart);
    refStartAbs = min(refStartAbs, blockStop - actualRefDur);

    fprintf('\n=== Block %d: Reference window (%.1fs - %.1fs) ===\n', ...
            b, refStartAbs, refStartAbs + actualRefDur);
            
    % Create block-specific output directory
    blockDir = fullfile(reconDirBase, sprintf('block_%d', b));
    if ~exist(blockDir,'dir'); mkdir(blockDir); end
    cd(blockDir);

    %% MOTION ESTIMATION
    % Configure motion estimation over entire block
    userConfig_motion.workDir = blockDir;
    userConfig_motion.startTime = blockStart;
    userConfig_motion.binDuration = blockStop - blockStart;

    % Snapshot range (entire block)
    userConfig_motion.snapStartTime = blockStart;
    userConfig_motion.snapStopTime = blockStop;
    
    % Define reference frame relative to block start
    userConfig_motion.regisRefRelativeTime_s = refStartAbs - blockStart;
    userConfig_motion.regisRefDuration_s = actualRefDur;
    
    % Enable motion estimation
    userConfig_motion.estimateMotion = true;
    ptbLmRunRecon(userConfig_motion);

    %% CREATE BLOCK REFERENCE IMAGE
    % Reconstruct ONLY the reference window (no motion estimation)
    userConfig_motion.estimateMotion = false;
    userConfig_motion.startTime = refStartAbs; 
    userConfig_motion.binDuration = actualRefDur;

    % This becomes the block reference image
    blockRefFrame = ptbLmRunRecon(userConfig_motion);
    blockRefFrames{b} = blockRefFrame;

    % Save reference frame to disk
    save(fullfile(blockDir,'blockRef.mat'),'blockRefFrame');
end

%% =========================
% STEP 2: GLOBAL REGISTRATION
%% =========================
% Align all block reference images to the middle block (global reference)

globalRefFrame = blockRefFrames{midBlock};

% Configure image registration (monomodal = same modality images)
[optimizer, metric] = imregconfig('monomodal');

% Increase iterations for better accuracy
optimizer.MaximumIterations = 500;

for b = 1:nBlocks
    if b == midBlock
        % Identity transform for reference block
        blockTransforms{b} = affine3d(eye(4));
        fprintf('Block %d is global reference.\n', b);
    else
        fprintf('Registering Block %d to global reference...\n', b);

        % Estimate rigid transformation
        tform = imregtform(blockRefFrames{b}, globalRefFrame, ...
                           'rigid', optimizer, metric);

        blockTransforms{b} = tform;
    end
end

%% =========================
% STEP 3: FRAME RECONSTRUCTION
%% =========================
% Reconstruct all frames and apply:
% 1. Motion correction
% 2. Global alignment

% Compute total number of frames
totalFrames = 0;
for b = 1:nBlocks
    dur = blockBoundaries(b,2)-blockBoundaries(b,1);
    totalFrames = totalFrames + ceil(dur/frameDurations(b));
end

dynPET = [];   % Final 4D dynamic PET dataset
frameIndex = 1;

for b = 1:nBlocks

    blockStart = blockBoundaries(b,1);
    blockStop  = blockBoundaries(b,2);
    frameDuration = frameDurations(b);

    blockDir = fullfile(reconDirBase, sprintf('block_%d', b));
    motionFilePath = fullfile(blockDir,'motion.mat');

    nFramesBlock = ceil((blockStop-blockStart)/frameDuration);

    for f = 1:nFramesBlock

        % Define frame time window
        frameStart = blockStart + (f-1)*frameDuration;
        frameStop  = min(frameStart + frameDuration, blockStop);

        %% ORIGINAL OUTPUT DIRECTORY
        frameDir = fullfile(blockDir, sprintf('frame_%03d', f));
        [~,~] = mkdir(frameDir);

        %% LOCAL SCRATCH DIRECTORY (RAM-based for speed)
        task = getCurrentTask();
        if isempty(task)
            workerID = 0;
        else
            workerID = task.ID;
        end

        % Create per-worker RAM disk directory
        localBase = fullfile('/dev/shm', ['worker_' num2str(workerID)]);
        if ~exist(localBase,'dir'); mkdir(localBase); end

        localFrameDir = fullfile(localBase, sprintf('frame_%03d', f));

        % Clean and recreate local directory
        if exist(localFrameDir,'dir')
            rmdir(localFrameDir,'s');
        end
        mkdir(localFrameDir);

        % Copy motion file locally for faster access
        copyfile(motionFilePath, fullfile(localFrameDir,'motion.mat'));

        %% SET LOCAL WORKDIR
        userConfig_recon.workDir = localFrameDir;
        userConfig_recon.startTime = frameStart;
        userConfig_recon.binDuration = frameStop-frameStart;
        userConfig_recon.estimateMotion = false;

        %% RECONSTRUCTION WITH RETRY LOGIC
        maxRetries = 3;
        for attempt = 1:maxRetries
            try
                frameVol = ptbLmRunRecon(userConfig_recon);
                break;
            catch ME
                if attempt == maxRetries
                    rethrow(ME);
                end
                pause(0.5 * attempt);
            end
        end

        %% COPY RESULTS BACK TO PERMANENT STORAGE
        copyfile(fullfile(localFrameDir,'*'), frameDir);

        % Clean up local RAM directory
        rmdir(localFrameDir,'s');

        %% GLOBAL ALIGNMENT (apply block transform)
        tform = blockTransforms{b};
        Rfixed = imref3d(size(globalRefFrame));

        frameVol = imwarp(frameVol, tform, ...
                          'OutputView', Rfixed, ...
                          'Interp', 'linear');

        %% INITIALIZE OUTPUT ARRAY IF FIRST FRAME
        if isempty(dynPET)
            [nX,nY,nZ] = size(frameVol);
            dynPET = zeros(nX,nY,nZ,totalFrames,'single');
        end

        % Store frame in 4D dataset
        dynPET(:,:,:,frameIndex) = frameVol;

        fprintf('Stored frame %d/%d\n', frameIndex, totalFrames);

        frameIndex = frameIndex + 1;
    end
end

%% =========================
% SAVE FINAL DATA
%% =========================
% Save globally motion-corrected dynamic PET dataset
outputFile = fullfile(reconDirBase, 'dynPET_globalAligned.mat');

save(outputFile,'dynPET','-v7.3');

fprintf('DONE: Global motion corrected dynPET saved.\n');