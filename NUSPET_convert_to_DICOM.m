%% ============================================
% dynPET → DICOM (File selection, output selection, rotation fix)
%% ============================================

%% ============================================
% SETTINGS & FILE SELECTION
%% ============================================
% 1. Let user select the .mat file containing dynPET
[fileName, filePath] = uigetfile('*.mat', 'Select dynPET .mat file');
if isequal(fileName,0)
    disp('User canceled file selection.');
    return;
end
inputFile = fullfile(filePath, fileName);

% 2. Let user select where the output folder should be created
outputParentDir = uigetdir(filePath, 'Select output parent directory');
if isequal(outputParentDir,0)
    disp('User canceled folder selection.');
    return;
end

% ---- OUTPUT: Create a new folder with timestamp ----
timestamp = datestr(now,'yyyymmdd_HHMMSS');
outputDir = fullfile(outputParentDir, ['dicom_export_', timestamp]);
mkdir(outputDir);

fprintf('Loading file: %s\n', inputFile);
fprintf('Exporting to: %s\n', outputDir);

%% ============================================
% LOAD DATA
%% ============================================
% Load .mat file
data = load(inputFile);

% Check that dynPET exists in the file
if ~isfield(data,'dynPET')
    error('Variable "dynPET" is missing in the file!');
end

% Extract dynamic PET data (4D: x, y, z, time)
dynPET = data.dynPET;

% Get dimensions
[nX,nY,nZ,nT] = size(dynPET);
fprintf('Size: %d x %d x %d x %d\n', nX,nY,nZ,nT);

%% ============================================
% DETERMINE VOXEL SIZE & DURATIONS
%% ============================================
% Define field of view (mm)
radialFov = 300;

% Compute voxel size assuming isotropic voxels
voxelSize = radialFov / nX;
sliceThickness = voxelSize;

% Define time blocks (same logic as reconstruction)
blockBoundaries     = [0 120; 120 220; 220 330; 330 3600];
frameDurationsBlock = [10; 20; 30; 60];

% Expand frame durations to match all frames
frameDurationsAll = [];
for b = 1:size(blockBoundaries,1)
    nFramesBlock = ceil((blockBoundaries(b,2) - blockBoundaries(b,1))/frameDurationsBlock(b));
    frameDurationsAll = [frameDurationsAll; repmat(frameDurationsBlock(b), nFramesBlock, 1)];
end

%% ============================================
% DICOM METADATA TEMPLATE
%% ============================================
% Create base metadata structure shared by all slices
metaTemplate = struct();

metaTemplate.PatientName = 'PET^Auto';
metaTemplate.PatientID   = '0001';
metaTemplate.Modality = 'PT';

% Unique identifiers for study and series
metaTemplate.StudyInstanceUID  = dicomuid;
metaTemplate.SeriesInstanceUID = dicomuid;

%% ============================================
% EXPORT TO DICOM
%% ============================================
instanceCounter = 1;     % Global instance counter for all slices
frameStartGlobal = 0;    % Keeps track of cumulative scan time

for t = 1:nT
    fprintf('Exporting frame %d/%d\n', t, nT);

    % Get duration of current frame
    frameDuration = frameDurationsAll(t);

    % Compute frame end time
    frameStopGlobal = frameStartGlobal + frameDuration;
    
    for z = 1:nZ
        % Extract one slice from current time frame
        img = dynPET(:,:,z,t);
        
        % --- FIX: Rotate image 90 degrees (transpose) ---
        % This corrects orientation mismatch between MATLAB and DICOM
        img = img'; 
        % ------------------------------------------------

        % Scale image intensity to 16-bit unsigned integer range
        scaledImg = uint16(rescale(img, 0, 65535));
        
        % Create filename for this slice
        filename = fullfile(outputDir, sprintf('f%03d_z%03d.dcm', t, z));

        % Copy metadata template and customize per slice
        meta = metaTemplate;

        % Unique instance number
        meta.InstanceNumber = instanceCounter;

        % Time information (in milliseconds, per DICOM standard)
        meta.FrameReferenceTime = frameStartGlobal * 1000;
        meta.ActualFrameDuration = frameDuration * 1000;

        % PET Image Storage SOP Class UID
        meta.SOPClassUID = '1.2.840.10008.5.1.4.1.1.128';

        % Unique identifier for this slice
        meta.SOPInstanceUID = dicomuid;

        % Spatial resolution (mm per pixel)
        meta.PixelSpacing = [1.172, 1.172];   % [row_spacing, column_spacing]

        % Image orientation (identity = axial slices, no rotation)
        meta.ImageOrientationPatient = [1 0 0 0 1 0];

        % Slice thickness and spacing
        meta.SliceThickness = 2.78;
        meta.SpacingBetweenSlices = 2.78;

        % Position of this slice in patient coordinates
        meta.ImagePositionPatient = [0 0 (z-1)*2.78];

        % Compute DICOM rescale factors to preserve original intensity values
        low = double(min(img(:)));
        high = double(max(img(:)));

        meta.RescaleIntercept = low;
        meta.RescaleSlope = (high - low) / 65535;
        
        % Write DICOM file
        dicomwrite(scaledImg, filename, meta, 'CreateMode','Copy');

        % Increment global instance counter
        instanceCounter = instanceCounter + 1;
    end

    % Update global time counter
    frameStartGlobal = frameStopGlobal;
end

%% ============================================
% DONE
%% ============================================
fprintf('\nDONE! DICOM files saved in:\n%s\n', outputDir);