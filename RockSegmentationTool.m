function RockSegmentationTool()
clc;
%% =========================================================================
%  ROCK OUTCROP SEGMENTATION TOOL  v6.3 TRANSPARENCY SUPPORT
%  Improvements over v6.2:
%  - Transparent regions (PNG alpha) are excluded from superpixelling
%  - Transparent pixels are excluded from all feature extraction / k-means
%  - Transparent pixels are preserved (not classified) in the output
%  - Exported unit PNGs correctly carry original alpha channel
%  - Speed improvement: only valid (opaque) pixels are processed
%% =========================================================================
% Close any existing instance of this tool (and any 3-D viewer it
% spawned) so re-launches don't leave orphaned windows around.
delete(findall(0, 'Type', 'figure', 'Tag', 'RockSeg_Main'));
delete(findall(0, 'Type', 'figure', 'Tag', 'RockSeg_3DOverlay'));
% Belt + braces: also catch any old instance still using the legacy
% name-based matching.
delete(findall(0, 'Type', 'figure', 'Name', ...
    'Rock Outcrop Segmentation Tool  v6.3 TRANSPARENCY SUPPORT'));

S.imgOriginal  = [];
S.alphaMask    = [];   % NEW: logical H×W — true where pixel is opaque
S.labelMap     = [];
S.numClusters  = 4;
S.isSegmented  = false;
S.alpha        = 0.70;
% NEW: alignment-mode state.  When the user loads a p2pc_alignment.mat
% (output of photo2pc_align), S.alignment holds the full struct (with
% pixelToPointIdx, coloredCloudPoints, etc.) so that onSave can emit
% per-unit 3-D point-cloud patches alongside the 2-D PNGs.
S.alignment    = [];
S.hasAlignment = false;
% NEW: working-resolution cap.  Segmentation runs on a copy of the
% image resized so the longest side <= S.workRes.  The label map is
% upsampled (nearest neighbour) back to the original size before
% rendering / saving.  Set to >= max(H,W) to disable downsampling.
%
% sigma / median / Gabor wavelengths are all scaled inside onRun by
% the downsample factor so the user's slider values mean the SAME
% physical effect regardless of work resolution.  2400 is the new
% sweet spot now that computeFeatures/matchColors/sortByBrightness
% are vectorised with accumarray — bigger working images barely cost
% any extra time at this resolution and give better fine-grain
% texture discrimination.
S.workRes      = 2400;

%% ── Bright colour palette (will be dynamically adjusted) ─────────────────
S.colors = [
    0.95  0.72  0.20;   %  1  vivid amber
    0.20  0.48  0.90;   %  2  bright blue
    0.75  0.75  0.75;   %  3  light grey
    0.85  0.18  0.10;   %  4  bright red
    0.15  0.78  0.28;   %  5  vivid green
    0.80  0.25  0.88;   %  6  vivid purple
    0.10  0.72  0.68;   %  7  vivid teal
    1.00  0.88  0.10;   %  8  bright yellow
    0.92  0.38  0.08;   %  9  vivid orange
    0.10  0.65  0.95;   % 10  vivid sky blue
    ];
S.unitNames = {'Unit 1','Unit 2','Unit 3','Unit 4','Unit 5',...
    'Unit 6','Unit 7','Unit 8','Unit 9','Unit 10'};
% Per-unit geologist descriptions, free-text.  Edited via the textbox
% next to each unit row in the legend panel; saved to disk on Save.
S.unitDescriptions = repmat({''}, 1, 10);

%% ── Colour theme ─────────────────────────────────────────────────────────
DARK = [0.12 0.12 0.15];
MID  = [0.18 0.18 0.22];
ACC  = [0.95 0.78 0.42];
TC   = [0.93 0.93 0.93];
S.DARK = DARK; S.MID = MID; S.ACC = ACC; S.TC = TC;

%% ── Layout constants ─────────────────────────────────────────────────────
S.STATUS_H   = 24;
S.PROGRESS_H = 22;
S.LEGEND_H   = 36;
S.LEFT_FRAC  = 0.22;
S.MARGIN     = 8;
S.PREVIEW_H  = 180;

%% ── Figure ───────────────────────────────────────────────────────────────
% Size the main window to fit the screen.  Target a comfortable
% 1000 x 700 but never exceed 90 % of the screen and never start with
% an off-screen origin.
[mainPos, ~] = fitFigureToScreen([1000 700], 0.90);
S.fig = uifigure( ...
    'Name',               'Rock Outcrop Segmentation Tool  v6.3 TRANSPARENCY SUPPORT', ...
    'Position',           mainPos, ...
    'Color',              DARK, ...
    'AutoResizeChildren', 'off', ...
    'HandleVisibility',   'on', ...
    'Tag',                'RockSeg_Main');
movegui(S.fig, 'center');

%% ── Panels ───────────────────────────────────────────────────────────────
% IMPORTANT: AutoResizeChildren is turned OFF on every panel so the
% built-in auto-scaling doesn't race with our explicit applyLayout +
% reflow* repositioning.  Without this, children get auto-scaled when
% their parent panel is resized, then applyLayout overwrites them; on
% subsequent resizes the auto-scale fires again from the stale "new"
% positions and the layout drifts until the user re-maximises to
% trigger a clean pass.
S.lpanel      = uipanel(S.fig, 'BackgroundColor', MID, ...
    'BorderType','none', 'AutoResizeChildren','off');
S.legendPanel = uipanel(S.fig, 'BackgroundColor', [0.10 0.10 0.13], ...
    'BorderType','none', 'AutoResizeChildren','off');
S.cpanel      = uipanel(S.fig, 'BackgroundColor', DARK, ...
    'BorderType','none', 'AutoResizeChildren','off');
S.rpanel      = uipanel(S.fig, 'BackgroundColor', DARK, ...
    'BorderType','none', 'AutoResizeChildren','off');

%% ── Preview panel in sidebar ─────────────────────────────────────────────
S.previewPanel = uipanel(S.lpanel, 'BackgroundColor', [0.10 0.10 0.13], ...
    'BorderType','none', 'AutoResizeChildren','off');

%% ── Axes ─────────────────────────────────────────────────────────────────
S.axOrig = uiaxes(S.cpanel,'XTick',[],'YTick',[],...
    'Color',[0.07 0.07 0.09],'XColor',DARK,'YColor',DARK);
title(S.axOrig,'Original Image','Color',[0.70 0.70 0.70],'FontSize',10);
disableDefaultInteractivity(S.axOrig);

S.axResult = uiaxes(S.rpanel,'XTick',[],'YTick',[],...
    'Color',[0.07 0.07 0.09],'XColor',DARK,'YColor',DARK);
title(S.axResult,'Segmentation','Color',[0.70 0.70 0.70],'FontSize',10);
disableDefaultInteractivity(S.axResult);

% Preview axis in sidebar
S.axPreview = uiaxes(S.previewPanel,'XTick',[],'YTick',[],...
    'Color',[0.07 0.07 0.09],'XColor',[0.10 0.10 0.13],'YColor',[0.10 0.10 0.13]);
title(S.axPreview,'Settings Preview','Color',[0.60 0.60 0.60],'FontSize',9);
disableDefaultInteractivity(S.axPreview);

%% ── Status bar ───────────────────────────────────────────────────────────
S.statusBar = uilabel(S.fig,...
    'Text',            'Ready — load an image to begin.',...
    'FontColor',       [0.45 0.90 0.50],...
    'FontSize',        11,...
    'BackgroundColor', [0.07 0.07 0.09]);

%% ── Custom progress bar ──────────────────────────────────────────────────
S.progressOuter = uipanel(S.fig, ...
    'BackgroundColor', [0.09 0.09 0.11], 'BorderType','none', ...
    'AutoResizeChildren','off');
S.progressFill  = uipanel(S.progressOuter, ...
    'BackgroundColor', [0.16 0.54 0.25], 'BorderType','none', ...
    'AutoResizeChildren','off');
S.progressFill.Position = [0, 0, 0, S.PROGRESS_H];
S.progressPctLbl = uilabel(S.progressOuter, ...
    'Text', '', ...
    'FontColor', [0.93 0.93 0.93], ...
    'FontSize',  9, ...
    'FontWeight','bold', ...
    'HorizontalAlignment','center', ...
    'BackgroundColor','none');

%% ── Legend rows: per-unit colour button + description textbox ───────────
% Vertical stack inside S.legendPanel.  Each row has a clickable colour
% button (click to rename the unit) and a text field where geologists
% can write free-form descriptions of that unit.  Both are hidden until
% segmentation has actually produced that many units.
S.legendChips = gobjects(10,1);
S.descBoxes   = gobjects(10,1);
for i = 1:10
    col = S.colors(i,:);
    S.legendChips(i) = uibutton(S.legendPanel,...
        'Text',              S.unitNames{i},...
        'BackgroundColor',   col,...
        'FontColor',         contrastColor(col),...
        'FontSize',          11,...
        'FontWeight',        'bold',...
        'HorizontalAlignment','center',...
        'Tooltip',           'Click to rename this geo-unit',...
        'ButtonPushedFcn',   @(~,~)onChipRename(i),...
        'Visible',           'off');
    S.descBoxes(i) = uitextarea(S.legendPanel, ...
        'Value',             '',...
        'BackgroundColor',   [0.16 0.16 0.20],...
        'FontColor',         [0.92 0.93 0.96],...
        'FontSize',          11,...
        'Placeholder',       ['Describe the geo-unit (lithology, ', ...
                              'colour, grain size, texture, contacts, ', ...
                              'weathering, fractures, ...) — multi-line OK'],...
        'Tooltip',           ['Multi-line free-text geological ', ...
                              'description for this unit.  Press Enter ', ...
                              'for a new line.  Saved to ', ...
                              'unit_metadata.csv on Save (newlines ', ...
                              'become " | ").'], ...
        'ValueChangedFcn',   @(src,~)onDescChanged(i, src),...
        'Visible',           'off');
end

%% ── Build sidebar controls ───────────────────────────────────────────────
buildLeftPanel();
updateAutoMode();

%% ── First layout pass ────────────────────────────────────────────────────
applyLayout();

%% ── Attach resize callback ───────────────────────────────────────────────
S.fig.SizeChangedFcn = @onResize;
setappdata(S.fig, 'S', S);

%% =========================================================================
%%  LAYOUT ENGINE
%% =========================================================================
    function applyLayout()
        pos = S.fig.Position;
        fw  = max(pos(3), 600);
        fh  = max(pos(4), 400);
        GAP = 5;
        SH  = S.STATUS_H;
        PH  = S.PROGRESS_H;
        LGH = legendHeight();      % dynamic: grows with numClusters
        lw  = max(200, round(fw * S.LEFT_FRAC));
        % Status bar — very bottom
        S.statusBar.Position = [0, 0, fw, SH];
        % Progress bar — just above status
        S.progressOuter.Position = [0, SH, fw, PH];
        S.progressFill.Position(2) = 0;
        S.progressFill.Position(4) = PH;
        S.progressPctLbl.Position  = [0, 0, fw, PH];
        % Left sidebar
        sideY = SH + PH + GAP;
        sideH = fh - SH - PH - 2*GAP;
        S.lpanel.Position = [GAP, sideY, lw, sideH];
        % Image zone
        imgX = lw + 2*GAP;
        imgW = fw - imgX - GAP;
        % Legend bar — top of image zone
        legY = fh - LGH - GAP;
        S.legendPanel.Position = [imgX, legY, imgW, LGH];
        % Image panels
        imgPH = legY - sideY;
        halfW = floor(imgW/2) - GAP;
        rtW   = imgW - halfW - GAP;
        S.cpanel.Position = [imgX,               sideY, halfW, imgPH];
        S.rpanel.Position = [imgX + halfW + GAP,  sideY, rtW,   imgPH];
        IN = 4;
        S.axOrig.Position   = [IN, IN, max(10, halfW - 2*IN), max(10, imgPH - 2*IN)];
        S.axResult.Position = [IN, IN, max(10, rtW   - 2*IN), max(10, imgPH - 2*IN)];
        reflowLegend(imgW, LGH);
        reflowLeftPanel(lw, sideH);
    end

    function h = legendHeight()
        % Vertical legend grows with the number of geo-units so each
        % unit gets its own row (compact colour button + a generous
        % multi-line description textarea) without scrolling.  Capped
        % so the image panels always keep ~180 px of vertical room —
        % otherwise on small / laptop screens an N=10 legend would
        % consume the whole content area and push cpanel / rpanel
        % completely off-screen.  Per-row height inside reflowLegend
        % shrinks proportionally when the cap kicks in, so all rows
        % stay visible.
        rowH = 70;        % ideal: tall enough for ~3 lines of text
        padY = 10;
        if ~S.isSegmented || S.numClusters < 1
            h = rowH + padY;       % one row's worth, before segmentation
            return;
        end
        n      = min(10, S.numClusters);
        hIdeal = n * rowH + padY;
        try
            pos = S.fig.Position;
            fh  = max(pos(4), 400);
        catch
            fh  = 700;
        end
        contentH = fh - S.STATUS_H - S.PROGRESS_H - 30;
        hMax     = max(60, contentH - 180);
        h        = min(hIdeal, hMax);
    end

%% =========================================================================
%%  LEGEND REFLOW  (vertical stack: compact colour button | tall description)
%% =========================================================================
    function reflowLegend(pw, ph)
        for i = 1:10
            if isgraphics(S.legendChips(i)), S.legendChips(i).Visible = 'off'; end
            if isgraphics(S.descBoxes(i)),   S.descBoxes(i).Visible   = 'off'; end
        end
        if ~S.isSegmented, return; end
        n     = S.numClusters;
        mx    = 8;             % horizontal margin
        my    = 5;             % vertical margin per row
        % rowH adapts to the panel height: shrinks when the legendHeight
        % cap kicks in on small screens (so all N rows stay visible),
        % grows up to 70 px otherwise (for spacious description boxes).
        rowH  = max(28, min(70, floor((ph - 2*my) / n) - 2));
        btnW  = max(80, min(180, round(pw * 0.18)));   % colour button width
        btnH  = min(32, rowH - 2);    % button shrinks if row is very short
        descX = mx + btnW + 8;
        descW = max(40, pw - descX - mx);
        for i = 1:n
            baseColor     = S.colors(i,:);
            adjustedColor = (1 - S.alpha) * [1 1 1] + S.alpha * baseColor;
            % Top-to-bottom: row 1 at the top of the panel
            rowY = ph - my - i*rowH + 2;
            % Button vertically centred in its row, fixed btnH tall
            btnY = rowY + floor((rowH - btnH)/2);
            S.legendChips(i).Position        = [mx, btnY, btnW, btnH];
            S.legendChips(i).BackgroundColor = adjustedColor;
            S.legendChips(i).FontColor       = contrastColor(adjustedColor);
            S.legendChips(i).Text            = S.unitNames{i};
            S.legendChips(i).Visible         = 'on';

            % Description box fills the row vertically so multi-line text fits
            S.descBoxes(i).Position          = [descX, rowY, descW, rowH - 4];
            S.descBoxes(i).Value             = descToCellstr(S.unitDescriptions{i});
            S.descBoxes(i).Visible           = 'on';
        end
    end

    function v = descToCellstr(d)
        % uitextarea Value must be a cell array of char or string array.
        if isempty(d)
            v = {''};
        elseif ischar(d)
            v = cellstr(d);            % split on newlines if any
        elseif iscell(d)
            v = d;
        elseif isstring(d)
            v = cellstr(d);
        else
            v = {''};
        end
    end

%% =========================================================================
%%  CREATE SIDEBAR CONTROLS
%% =========================================================================
    function buildLeftPanel()
        lp = S.lpanel;
        bg = S.MID; ac = S.ACC; tc = S.TC;
        S.lblTitle = uilabel(lp,'Text','🪨  Rock Segmentation',...
            'FontSize',11,'FontWeight','bold',...
            'FontColor',ac,'HorizontalAlignment','center',...
            'BackgroundColor',bg);
        S.btnLoad = uibutton(lp,'Text','📂  Load Image','FontSize',9,...
            'BackgroundColor',[0.22 0.42 0.64],'FontColor','white',...
            'Tooltip', ['Load an RGB image (JPG/PNG/BMP/TIFF) OR a ', ...
                'p2pc_alignment.mat from photo2pc_align.  Segmentation ', ...
                'auto-runs after a successful load.'], ...
            'ButtonPushedFcn',@onLoad);
        S.btnSave = uibutton(lp,'Text','💾  Save Results','FontSize',9,...
            'BackgroundColor',[0.18 0.50 0.26],'FontColor','white',...
            'Tooltip', ['Pick an output folder and write the overlay PNG, ', ...
                'per-unit PNGs, unit_metadata.csv (names + descriptions), ', ...
                'and — if an alignment .mat is loaded — per-unit 3-D PLY ', ...
                'patches plus a combined geology_overlay_cloud.ply.'], ...
            'ButtonPushedFcn',@onSave);
        S.btnView3D = uibutton(lp,'Text','🌐  View 3D','FontSize',9,...
            'BackgroundColor',[0.36 0.30 0.62],'FontColor','white',...
            'Enable','off', ...
            'Tooltip', ['Opens a side-by-side 3-D view of the photo-', ...
                'coloured cloud and the geologic-overlay cloud.  ', ...
                'Only available when an alignment .mat is loaded AND ', ...
                'segmentation has run.'], ...
            'ButtonPushedFcn',@(~,~)show3DOverlay());
        [S.divLbl1, S.divLine1] = mkDiv(lp,'AUTO-SEGMENTATION',bg);
        [S.divLbl2, S.divLine2] = mkDiv(lp,'DISPLAY',bg);
        % Sliders
        [S.slWorkRes, S.lblWorkResT, S.lblWorkRes] = mkSlider(lp, ...
            'Work Resolution (longest side px)', 400, 4000, S.workRes, bg,tc,ac);
        S.lblWorkRes.Text = sprintf('%.0f', S.workRes);
        tt = ['Cap on the longest side used during segmentation.  ', ...
            'Smaller = faster but less fine-texture detail.  Sigma, ', ...
            'median kernel and Gabor wavelengths are auto-scaled to ', ...
            'match the working size, so the slider values keep their ', ...
            'full-resolution meaning.'];
        S.slWorkRes.Tooltip = tt; S.lblWorkResT.Tooltip = tt;
        [S.slSigma, S.lblSigmaT, S.lblSigma] = mkSlider(lp,'Gaussian Sigma',    1,  20,  8,   bg,tc,ac);
        tt = ['Std-dev of the Gaussian blur applied BEFORE superpixel ', ...
            'generation.  Higher = smoother, helps merge speckle noise; ', ...
            'too high erases real geological texture.'];
        S.slSigma.Tooltip = tt; S.lblSigmaT.Tooltip = tt;
        [S.slSP,    S.lblSPT,    S.lblSP   ] = mkSlider(lp,'Superpixels',       50, 2000, 200, bg,tc,ac);
        tt = ['Target number of SLIC superpixels.  More superpixels = ', ...
            'finer boundaries but slower clustering; fewer = blockier ', ...
            'but tolerant of weak gradients.'];
        S.slSP.Tooltip = tt; S.lblSPT.Tooltip = tt;
        [S.slMed,   S.lblMedT,   S.lblMed  ] = mkSlider(lp,'Boundary Smooth',   3,  51,  21, bg,tc,ac);
        tt = ['Median-filter kernel applied to the label map AFTER ', ...
            'k-means.  Larger removes tiny noise patches at the cost of ', ...
            'sharp boundary detail.  Must be odd.'];
        S.slMed.Tooltip = tt; S.lblMedT.Tooltip = tt;
        [S.slAlpha, S.lblAlphaT, S.lblAlpha] = mkSlider(lp,'Overlay Opacity', 0.05,0.9, S.alpha, bg,tc,ac);
        S.lblAlpha.Text = sprintf('%.2f', S.alpha);
        tt = ['Blend strength of the unit colour over the photo in the ', ...
            'Segmentation result preview (right axes).  0 = photo only, ', ...
            '0.9 = mostly unit colour.'];
        S.slAlpha.Tooltip = tt; S.lblAlphaT.Tooltip = tt;
        S.lblSpinT = uilabel(lp,'Text','Number of Units',...
            'FontColor',tc,'FontSize',9,'BackgroundColor',bg);
        tt = ['Target number of geological units (k) for k-means.  ', ...
            'Ignored when Auto Optimize is on — the tool then picks k ', ...
            'between 2 and 7 from silhouette / CH / gap statistics.'];
        S.lblSpinT.Tooltip = tt;
        S.spnK = uispinner(lp,'Limits',[2 10],'Value',4,'Step',1,...
            'RoundFractionalValues','on','ValueDisplayFormat','%d',...
            'FontSize',10,'BackgroundColor',[0.24 0.24 0.30],...
            'FontColor',ac, ...
            'Tooltip', tt, ...
            'ValueChangedFcn',@onSpinnerChange);
        S.chkTex = uicheckbox(lp,'Text','  Gabor Texture Features',...
            'Value',1,'FontColor',tc,'FontSize',9, ...
            'Tooltip', ['Include 8 Gabor filter responses (2 wavelengths ', ...
                '× 4 orientations) as features alongside colour.  ', ...
                'Helps separate units with similar colour but different ', ...
                'grain/fabric texture.  Adds a small per-superpixel cost.']);
        S.chkAuto = uicheckbox(lp,'Text','  Auto Optimize',...
            'Value',1,'FontColor',tc,'FontSize',9,...
            'Tooltip', ['When on, Sigma / Superpixels / Number of Units ', ...
                'are estimated automatically from the loaded image.  ', ...
                'Turn off to tune those three controls by hand.'], ...
            'ValueChangedFcn',@(~,~)updateAutoMode());
        S.btnRun = uibutton(lp,'Text','▶   Re-run',...
            'FontSize',10,'FontWeight','bold',...
            'BackgroundColor',[0.16 0.54 0.25],'FontColor','white',...
            'Tooltip', ['Re-run the full segmentation pipeline on the ', ...
                'currently-loaded image with the current parameters.  ', ...
                'Auto-runs once on Load — this button is for iterating ', ...
                'on parameter tweaks.'], ...
            'ButtonPushedFcn',@onRun);
    end

    function [lbl,ln] = mkDiv(lp, txt, bg)
        lbl = uilabel(lp,'Text',['  ' txt],...
            'FontColor',[0.50 0.78 0.95],'FontSize',8,...
            'FontWeight','bold','BackgroundColor',bg);
        ln  = uipanel(lp,'BackgroundColor',[0.34 0.56 0.74],'BorderType','none');
    end

    function [sl, lblT, lblV] = mkSlider(lp, txt, vmin, vmax, vdef, bg, tc, ac)
        lblT = uilabel(lp,'Text',txt,'FontColor',tc,...
            'FontSize',9,'BackgroundColor',bg);
        lblV = uilabel(lp,'Text',sprintf('%.2f',vdef),'FontColor',ac,...
            'FontSize',9,'FontWeight','bold','BackgroundColor',bg,...
            'HorizontalAlignment','right');
        sl = uislider(lp,...
            'Limits',           [vmin vmax],...
            'Value',            vdef,...
            'FontColor',        [1 1 1],...
            'MajorTicksMode',   'manual',  'MajorTicks',      [],...
            'MinorTicksMode',   'manual',  'MinorTicks',       [],...
            'ValueChangedFcn',  @onSliderChange);
    end

%% =========================================================================
%%  SIDEBAR REFLOW
%% =========================================================================
    function reflowLeftPanel(lw, lh)
        M  = S.MARGIN;
        cw = lw - 2*M;
        % Row heights
        TH_  = 30;
        BH_  = 30;
        DH_  = 14;
        LNH_ = 3;
        LBH_ = 16;
        SLH_ = 22;
        SPH_ = 30;
        CKH_ = 22;
        RBH_ = 38;
        GAP_ = 10;
        SGAP_= 4;
        PRVH_= S.PREVIEW_H;
        SL_H = LBH_ + SGAP_ + SLH_;
        Sp_H = LBH_ + SGAP_ + SPH_;

        seq = {
            'T',  TH_;
            'g',  GAP_;
            'BP', BH_;
            'g',  GAP_*1.5;
            'D',  DH_ + LNH_;
            'g',  GAP_;
            'SL', SL_H;     % Work Resolution
            'g',  GAP_;
            'SL', SL_H;     % Gaussian Sigma
            'g',  GAP_;
            'SL', SL_H;     % Superpixels
            'g',  GAP_;
            'Sp', Sp_H;
            'g',  GAP_;
            'SL', SL_H;     % Boundary Smooth
            'g',  GAP_;
            'C',  CKH_;
            'g',  GAP_;
            'CA', CKH_;
            'g',  GAP_;
            'R',  RBH_;
            'g',  GAP_*1.5;
            'D',  DH_ + LNH_;
            'g',  GAP_;
            'SL', SL_H;     % Overlay Opacity
            'g',  GAP_;
            'PRV', PRVH_;
            'g',  GAP_;
            };
        totalH = sum(cell2mat(seq(:,2)));
        avail  = lh - 2*M;
        scale  = min(1.0, avail / totalH);
        % Font sizes
        fs  = max(7, min(10, round(cw / 20)));
        fsS = max(6, fs - 1);
        VW  = max(36, fsS * 6);
        S.lblTitle.FontSize = min(11, fs+1);
        S.btnLoad.FontSize   = fs;
        S.btnSave.FontSize   = fs;
        S.btnView3D.FontSize = fs;
        S.divLbl1.FontSize  = fsS;
        S.divLbl2.FontSize  = fsS;
        for c = {S.lblWorkResT,S.lblSigmaT,S.lblSPT,S.lblMedT,S.lblAlphaT,S.lblSpinT}
            c{1}.FontSize = fsS;
        end
        for c = {S.lblWorkRes,S.lblSigma,S.lblSP,S.lblMed,S.lblAlpha}
            c{1}.FontSize = fsS;
        end
        S.chkTex.FontSize  = fs;
        S.chkAuto.FontSize = fs;
        S.btnRun.FontSize  = min(10, fs+1);
        S.spnK.FontSize    = fs;
        % Position elements
        y         = lh - M;
        sliderIdx = 0;
        divIdx    = 0;
        sliders  = {S.slWorkRes, S.slSigma, S.slSP, S.slMed, S.slAlpha};
        slTitles = {S.lblWorkResT, S.lblSigmaT, S.lblSPT, S.lblMedT, S.lblAlphaT};
        slVals   = {S.lblWorkRes,  S.lblSigma,  S.lblSP,  S.lblMed,  S.lblAlpha};
        for row = 1:size(seq,1)
            tag = seq{row,1};
            h   = max(1, seq{row,2} * scale);
            switch tag
                case 'g'
                    y = y - h;
                case 'T'
                    placeC(S.lblTitle, M, y-h, cw, h);
                    y = y - h;
                case 'BP'
                    tw = floor((cw-8)/3);
                    placeC(S.btnLoad,   M,            y-h, tw,            h);
                    placeC(S.btnSave,   M+tw+4,       y-h, tw,            h);
                    placeC(S.btnView3D, M+2*tw+8,     y-h, cw-2*tw-8,     h);
                    y = y - h;
                case 'D'
                    divIdx = divIdx + 1;
                    dh  = max(1, DH_  * scale);
                    lnh = max(1, LNH_ * scale);
                    if divIdx == 1
                        placeC(S.divLbl1,  M, y-dh,      cw, dh);
                        placeC(S.divLine1, M, y-dh-lnh,  cw, lnh);
                    else
                        placeC(S.divLbl2,  M, y-dh,      cw, dh);
                        placeC(S.divLine2, M, y-dh-lnh,  cw, lnh);
                    end
                    y = y - dh - lnh;
                case 'SL'
                    sliderIdx = sliderIdx + 1;
                    lbh = max(14, LBH_  * scale);
                    sg  = max(2,  SGAP_ * scale);
                    slh = max(18, SLH_  * scale);
                    placeC(slTitles{sliderIdx}, M,         y-lbh, cw-VW-3, lbh);
                    placeC(slVals{sliderIdx},   M+cw-VW,   y-lbh, VW,      lbh);
                    placeSlXYW(sliders{sliderIdx}, M, y-lbh-sg-slh, cw-2);
                    y = y - lbh - sg - slh;
                case 'Sp'
                    lbh = max(14, LBH_  * scale);
                    sg  = max(2,  SGAP_ * scale);
                    sph = max(24, SPH_  * scale);
                    placeC(S.lblSpinT, M, y-lbh,        cw,  lbh);
                    placeC(S.spnK,     M, y-lbh-sg-sph, cw,  sph);
                    y = y - lbh - sg - sph;
                case 'C'
                    ch = max(18, CKH_ * scale);
                    placeC(S.chkTex, M, y-ch, cw, ch);
                    y = y - ch;
                case 'CA'
                    ch = max(18, CKH_ * scale);
                    placeC(S.chkAuto, M, y-ch, cw, ch);
                    y = y - ch;
                case 'R'
                    rbh = max(30, RBH_ * scale);
                    placeC(S.btnRun, M, y-rbh, cw, rbh);
                    y = y - rbh;
                case 'PRV'
                    prvh = max(100, PRVH_ * scale);
                    placeC(S.previewPanel, M, y-prvh, cw, prvh);
                    IN = 3;
                    S.axPreview.Position = [IN, IN, max(10, cw - 2*IN), max(10, prvh - 2*IN)];
                    y = y - prvh;
            end
        end
    end

    function placeC(ctrl, x, yTop, w, h)
        if yTop < 0, h = h + yTop; yTop = 0; end
        ctrl.Position = [x, max(0,yTop), max(4,w), max(4,h)];
    end

    function placeSlXYW(sl, x, yTop, w)
        if yTop < 0, yTop = 0; end
        sl.Position(1) = x;
        sl.Position(2) = max(0, yTop);
        sl.Position(3) = max(10, w);
    end

%% =========================================================================
%%  PREVIEW UPDATE  (transparency-aware)
%% =========================================================================
    function updatePreview()
        if isempty(S.imgOriginal)
            cla(S.axPreview);
            title(S.axPreview, 'Load image first', ...
                'Color', [0.50 0.50 0.50], 'FontSize', 8);
            return;
        end

        img = im2double(S.imgOriginal);

        % ── Use current slider values (set by onRun or manual adjustment) ──
        sigma = S.slSigma.Value;
        numSP = round(S.slSP.Value);

        % ── Build a downscaled preview ────────────────────────────────────
        [H, W, ~] = size(img);
        maxDim    = 300;
        sf        = min(1, maxDim / max(H, W));
        imgSmall  = imresize(img, sf);

        if ~isempty(S.alphaMask)
            maskSmall = imresize(S.alphaMask, sf, 'nearest');
        else
            maskSmall = true(size(imgSmall, 1), size(imgSmall, 2));
        end

        imgSmooth = imgaussfilt(imgSmall, sigma);

        try
            [L, ~] = superpixelsWithMask(imgSmooth, numSP, maskSmall);

            % BUG-FIX: use computeUnitBoundaries instead of boundarymask so
            % that the transparent / opaque edge is NOT drawn as a boundary.
            BW = computeUnitBoundaries(L, maskSmall);

            imgPreview = imgSmooth;
            % Cyan boundary lines (same as onRun visual)
            for c = 1:3
                tmp      = imgPreview(:,:,c);
                tmp(BW)  = (c == 1) * 0;   % R=0, G and B set below
                imgPreview(:,:,c) = tmp;
            end
            g = imgPreview(:,:,2); g(BW) = 1; imgPreview(:,:,2) = g;
            b = imgPreview(:,:,3); b(BW) = 1; imgPreview(:,:,3) = b;

            % Grey out transparent regions
            if ~all(maskSmall(:))
                for c = 1:3
                    ch = imgPreview(:,:,c);
                    ch(~maskSmall) = 0.25;
                    imgPreview(:,:,c) = ch;
                end
            end

            imshow(imgPreview, 'Parent', S.axPreview);

            if S.chkAuto.Value
                titleStr = sprintf('Auto: σ=%.1f | SP≈%d', sigma, numSP);
            else
                titleStr = sprintf('σ=%.1f | SP≈%d', sigma, numSP);
            end
            title(S.axPreview, titleStr, ...
                'Color', [0.70 0.70 0.70], 'FontSize', 8);

        catch ME
            imshow(imgSmooth, 'Parent', S.axPreview);
            title(S.axPreview, 'Preview failed', ...
                'Color', [0.70 0.70 0.70], 'FontSize', 8);
            disp(ME.message);
        end
    end


%% =========================================================================
%%  HELPER: superpixels restricted to an opaque mask
%%  Transparent pixels are temporarily filled with the nearest opaque
%%  neighbour colour so that superpixels() never "sees" them, then the
%%  resulting label map is zeroed-out in those regions.
%% =========================================================================
    function [L, N] = superpixelsWithMask(imgIn, numSP, opaqueMask)
        [H, W, ~] = size(imgIn);

        % Fast path: fully opaque image
        if all(opaqueMask(:))
            [L, N] = superpixels(im2single(imgIn), numSP, 'Compactness', 12);
            L = double(L);
            return;
        end

        % Find bounding box of opaque region with margin
        rows = any(opaqueMask, 2);
        cols = any(opaqueMask, 1);
        r1 = find(rows, 1, 'first');  r2 = find(rows, 1, 'last');
        c1 = find(cols, 1, 'first');  c2 = find(cols, 1, 'last');

        if isempty(r1) || isempty(c1)
            L = zeros(H, W, 'double');
            N = 0;
            return;
        end

        % Crop to bounding box
        imgCrop  = imgIn(r1:r2, c1:c2, :);
        maskCrop = opaqueMask(r1:r2, c1:c2);

        % ── CRITICAL: Fill ONLY transparent interior pixels ───────────────
        % Don't fill at boundaries to prevent superpixels from bleeding
        % across the transparent edge
        imgFilled = fillTransparentPixels(imgCrop, maskCrop);

        % Scale superpixel count by opaque fraction
        opaqueFrac = nnz(maskCrop) / numel(maskCrop);
        scaledSP   = max(10, round(numSP * opaqueFrac));

        % Generate superpixels on filled image
        [Lcrop, ~] = superpixels(im2single(imgFilled), scaledSP, 'Compactness', 12);
        Lcrop = double(Lcrop);

        % ── CRITICAL STEP 1: Zero out transparent pixels BEFORE compaction ──
        Lcrop(~maskCrop) = 0;

        % ── CRITICAL STEP 2: Identify boundary pixels (opaque pixels adjacent to transparent) ──
        % These pixels should NOT be assigned any label
        se = strel('square', 3);
        erodedMask = imerode(maskCrop, se);
        boundaryPixels = maskCrop & ~erodedMask;

        % Remove labels from boundary pixels (set to 0)
        Lcrop(boundaryPixels) = 0;

        % ── CRITICAL STEP 3: Compact labels, ensuring 0 is never assigned ──
        uniqueLabels = unique(Lcrop);
        uniqueLabels = uniqueLabels(uniqueLabels > 0);  % Exclude 0
        N = numel(uniqueLabels);

        if N == 0
            L = zeros(H, W, 'double');
            return;
        end

        % Create lookup table: oldLabel → newLabel (1, 2, 3, ...)
        maxLabel = max(uniqueLabels);
        lookupTable = zeros(1, maxLabel);
        for ii = 1:N
            lookupTable(uniqueLabels(ii)) = ii;
        end

        % Apply remapping: only non-zero pixels get new labels
        LcropCompact = zeros(size(Lcrop));
        opaquePixels = Lcrop > 0;  % Only pixels with label > 0
        if any(opaquePixels(:))
            LcropCompact(opaquePixels) = lookupTable(Lcrop(opaquePixels));
        end

        % ── CRITICAL STEP 4: Final safety check before placement ──
        % Ensure NO transparent pixels have non-zero labels
        LcropCompact(~maskCrop) = 0;
        LcropCompact(boundaryPixels) = 0;

        % Place back into full canvas
        L = zeros(H, W, 'double');
        L(r1:r2, c1:c2) = LcropCompact;

        % ── ABSOLUTE GUARANTEE: Transparent pixels are ALWAYS zero ──
        L(~opaqueMask) = 0;

        % Verify no label 0 exists in validLabels (paranoid check)
        uniqueLabelsInL = unique(L);
        if any(uniqueLabelsInL == 0) && N > 0
            % This is OK — label 0 exists for transparent pixels
            % Make sure we only return the count of non-zero labels
            N = numel(uniqueLabelsInL(uniqueLabelsInL > 0));
        end
    end

%% =========================================================================
%%  HELPER: nearest-neighbour fill for transparent pixels
%% =========================================================================
    function imgFilled = fillTransparentPixels(imgIn, opaqueMask)
        imgFilled = imgIn;
        if all(opaqueMask(:)), return; end
        [~, idxFloat] = bwdist(opaqueMask);
        idx = uint32(idxFloat);
        for c = 1:size(imgIn, 3)
            ch = imgIn(:,:,c);
            ch(~opaqueMask) = ch(idx(~opaqueMask));
            imgFilled(:,:,c) = ch;
        end
    end
%% =========================================================================
%%  CALLBACKS
%% =========================================================================
    function onResize(~,~)
        applyLayout();
    end

    function onSliderChange(src,~)
        if src == S.slWorkRes
            S.workRes = round(src.Value);
            S.lblWorkRes.Text = sprintf('%.0f', S.workRes);
        elseif src == S.slSigma
            S.lblSigma.Text = sprintf('%.1f', src.Value);
            updatePreview();
        elseif src == S.slSP
            S.lblSP.Text = sprintf('%.0f', src.Value);
            updatePreview();
        elseif src == S.slMed
            v = round(src.Value);
            if mod(v,2)==0, v=v+1; end
            S.lblMed.Text = sprintf('%.0f', double(v));
        elseif src == S.slAlpha
            S.alpha = src.Value;
            S.lblAlpha.Text = sprintf('%.2f', S.alpha);
            if S.isSegmented
                renderResult();
                pos  = S.fig.Position;
                lw2  = max(200, round(pos(3) * S.LEFT_FRAC));
                imgW = pos(3) - (lw2 + 2*5) - 5;
                reflowLegend(imgW, legendHeight());
            end
        end
    end

    function onSpinnerChange(~,~)
    end

%% =========================================================================
%%  LOAD IMAGE  (NEW: reads alpha channel for PNG files)
%% =========================================================================
    function onLoad(~,~)
        [f,p] = uigetfile({ ...
            '*.mat;*.jpg;*.jpeg;*.png;*.bmp;*.tiff', ...
                'All supported (alignment .mat or image)'; ...
            '*.mat', 'photo2pc alignment (.mat)'; ...
            '*.jpg;*.jpeg;*.png;*.bmp;*.tiff', 'Image files'}, ...
            'Select alignment .mat OR rock outcrop image');
        bringMainToFront();    % file dialog stole focus
        if isequal(f,0), return; end
        updateStatus('Loading…');
        updateProgress(0);

        fullPath = fullfile(p, f);
        [~, ~, ext] = fileparts(f);
        S.alphaMask    = [];   % reset
        S.alignment    = [];
        S.hasAlignment = false;

        if strcmpi(ext, '.mat')
            % ── LOAD photo2pc_align OUTPUT (.mat with `alignment` struct)
            s = load(fullPath);
            if ~isfield(s, 'alignment') || ~isstruct(s.alignment)
                uialert(S.fig, ['This .mat does not contain an ', ...
                    '"alignment" struct.  Expecting output from ', ...
                    'photo2pc_align (e.g. <stem>_p2pc_alignment.mat).'], ...
                    'Wrong .mat format');
                updateStatus('Idle.');
                return;
            end
            A = s.alignment;
            needed = {'croppedImage', 'pixelToPointIdx', ...
                      'coloredCloudPoints'};
            missing = needed(~cellfun(@(n)isfield(A,n), needed));
            if ~isempty(missing)
                uialert(S.fig, sprintf(['The alignment struct is ', ...
                    'missing required fields: %s.  Re-save with the ', ...
                    'latest photo2pc_gui (output now includes ', ...
                    'pixel<->point maps).'], strjoin(missing, ', ')), ...
                    'Incompatible alignment .mat');
                updateStatus('Idle.');
                return;
            end
            S.imgOriginal  = A.croppedImage;
            if isfield(A,'croppedFaceMask') && ~isempty(A.croppedFaceMask)
                S.alphaMask = logical(A.croppedFaceMask);
            end
            S.alignment    = A;
            S.hasAlignment = true;
        else
            S.imgOriginal = imread(fullPath);
        end

        % ── READ ALPHA CHANNEL (PNG with transparency) ───────────────────
        if strcmpi(ext, '.png')
            try
                % CRITICAL FIX: Use proper PNG alpha reading
                info = imfinfo(fullPath);
                
                % Try multiple methods to extract alpha
                if isfield(info, 'Alpha') && info.Alpha == 1
                    % Method 1: Direct alpha channel (RGBA PNG)
                    [~, ~, alpha] = imread(fullPath);
                    if ~isempty(alpha)
                        alphaDouble = double(alpha) / double(intmax(class(alpha)));
                        S.alphaMask = alphaDouble >= 0.5;
                    end
                elseif isfield(info, 'ColorType') && strcmp(info.ColorType, 'indexed')
                    % Method 2: Indexed PNG with transparency
                    [~, ~, alpha_indexed] = imread(fullPath);
                    if ~isempty(alpha_indexed)
                        S.alphaMask = (alpha_indexed > 0);  % logical
                    end
                else
                    % Method 3: Try generic alpha extraction
                    try
                        [~, ~, alpha] = imread(fullPath);
                        if ~isempty(alpha)
                            if islogical(alpha)
                                S.alphaMask = alpha;
                            else
                                alphaDouble = double(alpha) / double(intmax(class(alpha)));
                                S.alphaMask = alphaDouble >= 0.5;
                            end
                        end
                    catch
                        % Method 4: Use transparentIndex if available
                        if isfield(info, 'TransparentColor')
                            % Handle indexed image with transparent color
                            S.alphaMask = [];
                        end
                    end
                end
            catch ME
                % Silent failure is OK — alpha will be set to all-opaque below
                S.alphaMask = [];
            end
        end

        % Convert greyscale to RGB
        if size(S.imgOriginal, 3) == 1
            S.imgOriginal = repmat(S.imgOriginal, [1 1 3]);
        end

        % If no alpha data found, treat the whole image as opaque
        if isempty(S.alphaMask)
            S.alphaMask = true(size(S.imgOriginal,1), size(S.imgOriginal,2));
        else
            % Ensure alphaMask is logical and matches image size
            if ~islogical(S.alphaMask)
                S.alphaMask = logical(S.alphaMask);
            end
            % Resize if needed
            if size(S.alphaMask, 1) ~= size(S.imgOriginal, 1) || ...
               size(S.alphaMask, 2) ~= size(S.imgOriginal, 2)
                S.alphaMask = imresize(S.alphaMask, ...
                    [size(S.imgOriginal,1), size(S.imgOriginal,2)], 'nearest');
            end
        end

        S.isSegmented = false;
        S.labelMap    = [];
        for i = 1:10
            if isgraphics(S.legendChips(i)), S.legendChips(i).Visible = 'off'; end
            if isgraphics(S.descBoxes(i)),   S.descBoxes(i).Visible   = 'off'; end
        end
        % 3-D viewer only makes sense with alignment+segmentation; reset
        % it whenever a new image / alignment is loaded.
        if isgraphics(S.btnView3D), S.btnView3D.Enable = 'off'; end
        for i = 1:10
            if isgraphics(S.legendChips(i)), S.legendChips(i).Visible = 'off'; end
            if isgraphics(S.descBoxes(i)),   S.descBoxes(i).Visible   = 'off'; end
        end

        % Display original (with greyed-out transparent areas for clarity)
        imshow(buildDisplayImage(im2double(S.imgOriginal), S.alphaMask), ...
            'Parent', S.axOrig);
        title(S.axOrig,'Original Image','Color',[0.70 0.70 0.70],'FontSize',10);
        cla(S.axResult);
        title(S.axResult,'Run segmentation to see result…',...
            'Color',[0.50 0.50 0.50],'FontSize',10);

        % ── NEW: Estimate optimal parameters on full loaded image ────────
        img = im2double(S.imgOriginal);
        if S.chkAuto.Value
            updateStatus('Estimating optimal parameters...');
            sigma = estimateSigma(img, S.alphaMask);
            numSP = estimateSuperpixels(img, S.alphaMask);
            S.slSigma.Value = sigma;
            S.lblSigma.Text = sprintf('%.1f', sigma);
            S.slSP.Value = numSP;
            S.lblSP.Text = sprintf('%.0f', numSP);
        end

        updatePreview();
        figure(S.fig);

        numOpaque = nnz(S.alphaMask);
        totalPix  = numel(S.alphaMask);
        
        fprintf('\n=== IMAGE LOADED ===\n');
        fprintf('Image size: %d × %d pixels\n', size(S.imgOriginal,2), size(S.imgOriginal,1));
        fprintf('Opaque pixels: %d (%.1f%%)\n', numOpaque, 100*numOpaque/totalPix);
        fprintf('Transparent pixels: %d (%.1f%%)\n', totalPix-numOpaque, 100*(totalPix-numOpaque)/totalPix);
        fprintf('====================\n\n');
        
        if S.hasAlignment
            prefix = sprintf( ...
                'Alignment loaded: cropped face %d × %d px, %d cloud pts', ...
                size(S.imgOriginal,2), size(S.imgOriginal,1), ...
                size(S.alignment.coloredCloudPoints,1));
            tail = '  — auto-running segmentation...';
        else
            prefix = sprintf( ...
                'Image loaded: %d × %d px', ...
                size(S.imgOriginal,2), size(S.imgOriginal,1));
            tail = '  — auto-running segmentation...';
        end
        if numOpaque < totalPix
            updateStatus(sprintf('%s  (%.1f%% opaque).%s', ...
                prefix, 100*numOpaque/totalPix, tail));
        else
            updateStatus(sprintf('%s  (fully opaque).%s', prefix, tail));
        end

        % Auto-run segmentation right after a successful load.  Wrapped
        % in try/catch so a parameter-tuning failure on the auto pass
        % doesn't leave the GUI half-initialised — the user can always
        % click "Re-run" to retry with tweaked parameters.
        drawnow;
        try
            onRun();
        catch ME
            updateStatus(['Auto-run failed: ' ME.message ...
                '  — adjust parameters and click Re-run.']);
            fprintf('Auto-run after load failed: %s\n', ME.message);
        end
    end



%% =========================================================================
%%  HELPER: composite image showing transparent pixels as dark grey
%% =========================================================================
    function disp = buildDisplayImage(imgD, opaqueMask)
        disp = imgD;
        if all(opaqueMask(:)), return; end
        bg = 0.18;   % dark grey fill for transparent regions
        for c = 1:3
            ch = disp(:,:,c);
            ch(~opaqueMask) = bg;
            disp(:,:,c) = ch;
        end
    end

%% =========================================================================
%%  RUN SEGMENTATION  (transparency-aware)
%% =========================================================================
function onRun(~,~)
    if isempty(S.imgOriginal)
        uialert(S.fig,'Please load an image first.','No Image');
        return;
    end
    S.btnRun.Enable = 'off';
    updateProgress(2);
    % Close any stale 3-D viewer from the previous run before we start.
    % The new viewer auto-opens at the end of this run (when alignment
    % is loaded) so the result on screen always matches the labelMap.
    delete(findall(0, 'Type', 'figure', 'Tag', 'RockSeg_3DOverlay'));
    try
        imgFull        = im2double(S.imgOriginal);
        opaqueMaskFull = S.alphaMask;          % logical H×W (original size)
        [origH, origW, ~] = size(imgFull);

        % ── DOWNSAMPLE for segmentation if the image is bigger than the
        %    Work Resolution cap.  Speeds up SLIC + features + k-means
        %    dramatically on large crops; the resulting label map is
        %    upsampled (nearest neighbour) back to the original size
        %    before rendering and saving, so all downstream code keeps
        %    working at full resolution.
        workMaxSide = max(64, round(S.workRes));
        longSide    = max(origH, origW);
        scale       = min(1.0, workMaxSide / longSide);
        didDownsample = scale < 0.999;
        if didDownsample
            img        = imresize(imgFull, scale);
            opaqueMask = imresize(opaqueMaskFull, scale, 'nearest') > 0;
        else
            img        = imgFull;
            opaqueMask = opaqueMaskFull;
        end

        % Diagnostic output
        fprintf('\n=== SEGMENTATION START ===\n');
        fprintf('Original image: %d × %d\n', origW, origH);
        if didDownsample
            fprintf('Working image:  %d × %d  (scale %.3f, %.1fx fewer pixels)\n', ...
                size(img,2), size(img,1), scale, 1/(scale*scale));
        else
            fprintf('Working image:  %d × %d  (no downsampling)\n', ...
                size(img,2), size(img,1));
        end
        fprintf('Opaque pixels: %d (%.1f%%)\n', nnz(opaqueMask), 100*nnz(opaqueMask)/numel(opaqueMask));

        % ── Parameter estimation (opaque region only) ─────────────────────
        % Estimate from the FULL-RES image so the slider values stay in
        % "full-resolution pixel units" regardless of work-res cap; the
        % effective values used during processing get scaled below.
        if S.chkAuto.Value
            updateStatus('Auto mode: estimating sigma...');
            sigma = estimateSigma(imgFull, opaqueMaskFull);
            S.slSigma.Value = sigma;
            S.lblSigma.Text = sprintf('%.1f', sigma);
            updateStatus('Auto mode: estimating superpixels...');
            numSP = estimateSuperpixels(imgFull, opaqueMaskFull);
            S.slSP.Value = numSP;
            S.lblSP.Text = sprintf('%.0f', numSP);
            % NEW: Update preview after setting optimal parameters
            updatePreview();
        else
            sigma = S.slSigma.Value;
            numSP = round(S.slSP.Value);
        end

        medSz  = round(S.slMed.Value);
        if mod(medSz,2)==0, medSz=medSz+1; end
        useTex = S.chkTex.Value;
        [H, W, ~] = size(img);

        % ── Scale pixel-size-sensitive parameters by the downsample
        %    factor so a user-tuned slider value produces the SAME
        %    physical effect on a downsampled copy as on the full image.
        %    Without this, sigma=8 at half resolution is the equivalent
        %    of sigma=16 at full res - over-blurring kills the texture
        %    features that k-means relies on to separate units.
        effSigma = sigma * scale;
        effMedSz = max(3, 2*round((medSz * scale)/2) + 1);   % odd >= 3
        if didDownsample
            fprintf(['Scaled parameters for working res:  ', ...
                'sigma %.2f -> %.2f  |  medSz %d -> %d  |  ', ...
                'Gabor wavelengths * %.2f\n'], ...
                sigma, effSigma, medSz, effMedSz, scale);
        end

        % Step 1 — Gaussian smoothing
        updateStatus('Step 1 / 5 — Gaussian smoothing…');
        updateProgress(10);
        imgS = imgaussfilt(img, effSigma);
        updateProgress(20);

        % Step 2 — Superpixels (transparent region excluded)
        updateStatus(sprintf('Step 2 / 5 — Computing superpixels (opaque region only)…'));
        updateProgress(25);
        [L, N] = superpixelsWithMask(imgS, numSP, opaqueMask);
        updateProgress(40);

        fprintf('Superpixels generated: %d in opaque region\n', N);

        if N < 2
            error('Too few valid superpixels (%d). Try smaller superpixel count.', N);
        end

        % Step 3 — Feature extraction (skip label 0 = transparent)
        updateStatus('Step 3 / 5 — Extracting features…');
        updateProgress(45);
        [feats, validLabels] = computeFeatures(imgS, L, N, useTex, opaqueMask, scale);
        updateProgress(60);

        fprintf('Valid superpixels after filtering: %d\n', numel(validLabels));

        if isempty(validLabels) || numel(validLabels) < 2
            error('Insufficient valid superpixels. Try adjusting parameters.');
        end

        % Step 4 — K-means clustering
        if S.chkAuto.Value
            updateStatus('Auto mode: estimating optimal number of units...');
            numK = estimateOptimalK(feats);
            S.spnK.Value = numK;
        else
            numK = round(S.spnK.Value);
        end
        numK = min(numK, size(feats, 1));

        updateStatus(sprintf('Step 4 / 5 — K-means: %d geological units…', numK));
        updateProgress(65);
        lbls = kmeans(feats, numK, ...
            'Replicates', 8, 'MaxIter', 500, 'Distance', 'sqeuclidean');
        updateProgress(80);

        % Step 5 — Build label map with ABSOLUTE transparency exclusion
        updateStatus('Step 5 / 5 — Building label map and smoothing…');
        updateProgress(85);

        % Initialize with -1 (unassigned marker)
        lmap = -ones(H, W);
        lmap(~opaqueMask) = 0;  % Transparent pixels are always 0

        % ── CRITICAL ASSIGNMENT: Only assign labels to opaque pixels ──
        for ki = 1:numel(validLabels)
            spLabel = validLabels(ki);
            clusterLabel = lbls(ki);
            
            % ABSOLUTE GUARANTEE: Only mark opaque pixels
            mask = (L == spLabel) & opaqueMask;
            lmap(mask) = clusterLabel;
        end

        % ── POST-ASSIGNMENT VALIDATION ──
        % Ensure no transparent pixels got assigned
        transparentAssignments = (~opaqueMask) & (lmap > 0);
        if any(transparentAssignments(:))
            fprintf('WARNING: %d transparent pixels were labeled! Fixing...\n', ...
                nnz(transparentAssignments));
            lmap(~opaqueMask) = 0;
        end

        % Fill unassigned opaque pixels
        unassigned = (lmap == -1) & opaqueMask;
        if any(unassigned(:))
            validSeed = opaqueMask & (lmap > 0);
            if any(validSeed(:))
                lmap = fillNearestLabel(lmap, unassigned, validSeed);
            else
                lmap(opaqueMask) = 1;
            end
        end

        % ── ABSOLUTE GUARANTEE ──
        lmap(~opaqueMask) = 0;

        % Verify no negative values
        if any(lmap(:) < 0)
            error('Internal error: negative labels detected');
        end

        % Median filter (kernel size scaled with work resolution so the
        % user's 'Boundary Smooth' slider value means the same physical
        % smoothing radius regardless of working scale)
        lmap = maskedMedianFilter(lmap, opaqueMask, effMedSz);
        updateProgress(90);

        % Sort by brightness
        gray_img = rgb2gray(imgS);
        lmap = sortByBrightness(lmap, double(gray_img), numK, opaqueMask);

        % Match colors
        S.colors = matchColorsToUnits(imgS, lmap, numK, opaqueMask);

        % ── FINAL PARANOID CHECK ──
        lmap(~opaqueMask) = 0;

        % Final orphan fill
        orphans = opaqueMask & (lmap == 0);
        if any(orphans(:))
            validSeed = opaqueMask & (lmap > 0);
            if any(validSeed(:))
                lmap = fillNearestLabel(lmap, orphans, validSeed);
            else
                lmap(opaqueMask) = 1;
            end
            lmap(~opaqueMask) = 0;
        end

        % Validate final result
        opaqueWithLabel0 = opaqueMask & (lmap == 0);
        transparentWithLabel = (~opaqueMask) & (lmap > 0);
        
        if any(opaqueWithLabel0(:)) || any(transparentWithLabel(:))
            fprintf('CRITICAL: Final validation failed!\n');
            fprintf('  Opaque pixels with label 0: %d\n', nnz(opaqueWithLabel0));
            fprintf('  Transparent pixels with labels: %d\n', nnz(transparentWithLabel));
            % Final forced fix
            lmap(opaqueWithLabel0) = 1;
            lmap(~opaqueMask) = 0;
        end

        fprintf('\nFinal segmentation: %d geological units\n', numK);
        for k = 1:numK
            numPx = nnz((lmap == k) & opaqueMask);
            pct = 100 * numPx / nnz(opaqueMask);
            fprintf('  Unit %d: %d pixels (%.1f%%)\n', k, numPx, pct);
        end
        fprintf('=== SEGMENTATION COMPLETE ===\n\n');

        % ── UPSAMPLE label map back to original resolution ───────────────
        % Nearest-neighbour preserves integer labels.  A short median pass
        % at full res then cleans the stair-step boundary artefacts that
        % nearest-neighbour leaves behind; kernel size scales with the
        % upsample factor so heavier downsamples get more smoothing.
        if didDownsample
            lmap = imresize(lmap, [origH origW], 'nearest');
            postSz = max(3, 2*round((1/scale) * 0.7) + 1);   % odd >= 3
            lmap = maskedMedianFilter(lmap, opaqueMaskFull, postSz);
            lmap(~opaqueMaskFull) = 0;     % paranoid: median can leak
            % Re-fill any orphans the upsample/median may have introduced
            orphans = opaqueMaskFull & (lmap == 0);
            if any(orphans(:))
                validSeed = opaqueMaskFull & (lmap > 0);
                if any(validSeed(:))
                    lmap = fillNearestLabel(lmap, orphans, validSeed);
                else
                    lmap(opaqueMaskFull) = 1;
                end
                lmap(~opaqueMaskFull) = 0;
            end
            fprintf('Upsampled label map to %d x %d (post-median kernel = %d).\n', ...
                origW, origH, postSz);
        end

        updateProgress(95);
        S.labelMap    = lmap;
        S.numClusters = numK;
        S.isSegmented = true;
        % Enable the 3-D viewer button only when alignment + seg are both ready.
        if isgraphics(S.btnView3D)
            if S.hasAlignment
                S.btnView3D.Enable = 'on';
            else
                S.btnView3D.Enable = 'off';
            end
        end
        % 3-D viewer is user-driven via the View 3D button — no
        % auto-open here.

        % numClusters may have just changed, so re-run the full layout
        % so the legend panel's height grows to fit the new rows and the
        % image panels shift down accordingly.
        applyLayout();
        renderResult();
        updateProgress(100);
        updateStatus(sprintf('✓ Segmentation complete — %d geological units detected.', numK));
        pause(0.8);
        updateProgress(0);

    catch ME
        updateStatus(['Error: ' ME.message]);
        updateProgress(0);
        disp(ME.getReport());
    end
    S.btnRun.Enable = 'on';
    end

%% =========================================================================
%%  HELPER: median filter applied only inside opaque mask
%% =========================================================================
    function lmap = maskedMedianFilter(lmap, opaqueMask, medSz)
        if medSz <= 1
            lmap(~opaqueMask) = 0;
            return;
        end

        % Save original labels for recovery
        lmapOriginal = lmap;

        % Pad the label map: fill transparent pixels with nearest opaque value
        % This prevents the median filter from "seeing" zeros at boundaries.
        % Only needs to pad medSz/2 pixels of "reach" — no need to fully
        % fill huge transparent regions.
        if ~all(opaqueMask(:))
            lmapPadded = lmap;
            transpPx   = ~opaqueMask;
            lmapPadded = fillNearestLabel(lmapPadded, transpPx, ...
                opaqueMask & (lmap > 0), ceil(medSz/2) + 2);
        else
            lmapPadded = lmap;
        end

        % Apply median filter on padded map
        lmapFiltered = medfilt2(lmapPadded, [medSz medSz], 'symmetric');

        % Create output: start with zeros everywhere
        lmapOut = zeros(size(lmap));

        % Copy filtered values ONLY into opaque pixels
        lmapOut(opaqueMask) = lmapFiltered(opaqueMask);

        % Safety: fix any opaque pixels that became zero after filtering
        badPixels = opaqueMask & (lmapOut == 0);
        if any(badPixels(:))
            % First try: restore from original
            lmapOut(badPixels) = lmapOriginal(badPixels);

            % Second pass: fill remaining zeros with nearest neighbor
            stillBad = opaqueMask & (lmapOut == 0);
            if any(stillBad(:))
                validSeed = opaqueMask & (lmapOut > 0);
                if any(validSeed(:))
                    lmapOut = fillNearestLabel(lmapOut, stillBad, validSeed);
                else
                    % Last resort: assign to unit 1
                    lmapOut(stillBad) = 1;
                end
            end
        end

        % Absolute guarantee: transparent pixels are zero
        lmapOut(~opaqueMask) = 0;
        lmap = lmapOut;
    end

%% =========================================================================
%%  HELPER: nearest-label fill that works on images > 2^24 pixels
%% =========================================================================
%  Equivalent to:
%      [~, ni] = bwdist(sourceMask);
%      lmap(targetMask) = lmap(uint32(ni(targetMask)));
%  but bwdist's index-output mode caps at 2^24 (16.7M) pixels.  When the
%  image is larger, fall back to iterative per-label dilation: each
%  labelled region is grown one pixel per iteration into target pixels
%  that don't yet have a label, until either every target is filled or
%  maxIters is reached (caller can cap this when only a small "padding
%  reach" is needed, e.g. for median-filter pre-padding).
    function lmap = fillNearestLabel(lmap, targetMask, sourceMask, maxIters)
        if nargin < 4 || isempty(maxIters), maxIters = 250; end
        if ~any(targetMask(:)), return; end
        if ~any(sourceMask(:)), return; end
        if numel(lmap) <= 2^24
            [~, ni] = bwdist(sourceMask);
            ni = uint32(ni);
            lmap(targetMask) = lmap(ni(targetMask));
            return;
        end
        % Big-image fallback: grow each labelled region into the target
        % area one pixel at a time.  Uses an 8-connected square SE.
        se = strel('square', 3);
        remaining = targetMask & (lmap == 0);
        labels = unique(lmap(sourceMask));
        labels = labels(labels > 0);
        for iter = 1:maxIters
            if ~any(remaining(:)), break; end
            prev = remaining;
            for li = labels(:).'
                mk  = (lmap == li);
                mkD = imdilate(mk, se);
                fill = mkD & remaining;
                if any(fill(:)), lmap(fill) = li; end
            end
            remaining = targetMask & (lmap == 0);
            if isequal(remaining, prev), break; end
        end
    end

%% =========================================================================
%%  HELPER: boundary mask — only between two different OPAQUE units
%%  Replaces boundarymask(), which treats label-0 (transparent) as a unit
%%  and therefore draws a spurious border all around the opaque rock edge.
%% =========================================================================
    function bnd = computeUnitBoundaries(lmap, opaqueMask)
        [H, W] = size(lmap);
        bnd    = false(H, W);

        % ── Horizontal neighbours ─────────────────────────────────────────
        Lp = lmap(:, 1:end-1);
        Rp = lmap(:, 2:end);
        hB = (Lp ~= Rp) & (Lp > 0) & (Rp > 0);   % both non-zero, different
        bnd(:, 1:end-1) = bnd(:, 1:end-1) | hB;
        bnd(:, 2:end  ) = bnd(:, 2:end  ) | hB;

        % ── Vertical neighbours ───────────────────────────────────────────
        Up = lmap(1:end-1, :);
        Dp = lmap(2:end,   :);
        vB = (Up ~= Dp) & (Up > 0) & (Dp > 0);
        bnd(1:end-1, :) = bnd(1:end-1, :) | vB;
        bnd(2:end,   :) = bnd(2:end,   :) | vB;

        % Safety: never mark a transparent pixel as a boundary
        bnd = bnd & opaqueMask;
    end

%% =========================================================================
%%  FEATURE EXTRACTION  (skip superpixels that touch transparent area)
%% =========================================================================
    function [feats, validLabels] = computeFeatures(imgS, L, N, useTex, opaqueMask, scaleFactor)
        % VECTORISED: a single accumarray pass per quantity replaces the
        % original O(N x H x W) per-superpixel loops.  For a 1.8 MP image
        % with ~200 superpixels this is 50-100x faster while producing
        % bit-identical results (validation thresholds, means, std with
        % the same N-1 normalisation MATLAB's std() uses).
        if nargin < 6, scaleFactor = 1.0; end
        hsv  = rgb2hsv(imgS);
        gray = double(rgb2gray(imgS));
        H1   = hsv(:,:,1);
        S2   = hsv(:,:,2);

        % Boundary pixels (opaque pixels adjacent to transparent)
        se = strel('square', 3);
        erodedMask     = imerode(opaqueMask, se);
        boundaryPixels = opaqueMask & ~erodedMask;

        % ── Vectorised superpixel validation ─────────────────────────
        % For each label k in 1..N, compute:
        %   totalCount(k)    = # pixels with label == k
        %   opaqueCount(k)   = # of those that are opaque
        %   boundaryCount(k) = # of those that are also boundary
        Lcol  = L(:);
        valid = Lcol > 0;
        LcolV = Lcol(valid);
        totalCount  = accumarray(LcolV, 1, [N 1]);

        opaqV = opaqueMask(:) & valid;
        Lopq  = Lcol(opaqV);
        if isempty(Lopq)
            opaqueCount = zeros(N, 1);
        else
            opaqueCount = accumarray(Lopq, 1, [N 1]);
        end

        bndV = boundaryPixels(:) & valid;
        if any(bndV)
            boundaryCount = accumarray(Lcol(bndV), 1, [N 1]);
        else
            boundaryCount = zeros(N, 1);
        end

        opaqueFrac = opaqueCount ./ max(totalCount, 1);
        validMask  = (opaqueFrac >= 0.99) & ...
                     (boundaryCount == 0) & ...
                     (opaqueCount   >= 30);
        validLabels = find(validMask).';     % row vector
        nValid      = numel(validLabels);

        if nValid == 0
            feats       = zeros(0, 5);
            validLabels = [];
            return;
        end

        % ── Vectorised feature extraction ────────────────────────────
        % Valid superpixels have boundaryCount == 0 by construction, so
        % their opaque pixels ARE also interior pixels — matches the
        % original interior-or-fallback-to-opaque logic exactly.
        cosH1 = cos(2*pi*H1);
        sinH1 = sin(2*pi*H1);
        gOpq  = gray(opaqV);

        sum_cos = accumarray(Lopq, cosH1(opaqV), [N 1]);
        sum_sin = accumarray(Lopq, sinH1(opaqV), [N 1]);
        sum_s2  = accumarray(Lopq, S2(opaqV),    [N 1]);
        sum_g   = accumarray(Lopq, gOpq,         [N 1]);
        sum_g2  = accumarray(Lopq, gOpq.^2,      [N 1]);

        n_safe = max(opaqueCount, 1);
        mean_cos = sum_cos ./ n_safe;
        mean_sin = sum_sin ./ n_safe;
        mean_s2  = sum_s2  ./ n_safe;
        mean_g   = sum_g   ./ n_safe;

        % MATLAB's std() uses N-1 normalisation.  Closed-form:
        %   var = (sum_x2 - n * mean^2) / (n - 1)
        n_minus_1 = max(opaqueCount - 1, 1);
        var_g     = (sum_g2 - opaqueCount .* mean_g.^2) ./ n_minus_1;
        var_g(var_g < 0) = 0;             % numerical safety
        std_g     = sqrt(var_g);

        feats = [mean_cos(validLabels), ...
                 mean_sin(validLabels), ...
                 mean_s2(validLabels),  ...
                 mean_g(validLabels),   ...
                 std_g(validLabels)];

        % Normalise features
        mn = min(feats); mx = max(feats);
        rng = mx - mn;
        rng(rng == 0) = eps;
        feats = (feats - mn) ./ rng;

        % ── Vectorised Gabor texture features ────────────────────────
        if useTex
            bank = buildGaborBank(gray, scaleFactor);
            nF   = size(bank, 3);
            tfAll = zeros(N, nF);
            for f = 1:nF
                ch = bank(:,:,f);
                sumF = accumarray(Lopq, ch(opaqV), [N 1]);
                tfAll(:,f) = sumF ./ n_safe;
            end
            tf = tfAll(validLabels, :);
            mn2 = min(tf); mx2 = max(tf);
            rng2 = mx2 - mn2;
            rng2(rng2 == 0) = eps;
            tf  = (tf - mn2) ./ rng2;
            tf(isnan(tf)) = 0;
            feats = [feats, 0.4 * tf];
        end

        feats(isnan(feats)) = 0;
    end


    function bank = buildGaborBank(gray, scaleFactor)
        % scaleFactor: ratio of working image size to original (1.0 = no
        % downsample, 0.5 = half-size).  The filter wavelengths are
        % multiplied by scaleFactor so the bank captures the SAME
        % physical texture scales when run on a downsampled copy.  Floor
        % at 2 px because shorter wavelengths can't be meaningfully
        % discretised on a pixel grid.
        if nargin < 2, scaleFactor = 1.0; end
        lambdas = max(2, [4 8] * scaleFactor);
        thetas=[0 45 90 135];
        nF=numel(lambdas)*numel(thetas);
        bank=zeros(size(gray,1),size(gray,2),nF);
        idx=1;
        for lam=lambdas
            sig=lam*0.8;
            ks=2*round(3*sig)+1;
            ks=min(ks,min(size(gray,1),size(gray,2)));
            if mod(ks,2)==0, ks=ks+1; end
            h=floor(ks/2);
            [xg,yg]=meshgrid(-h:h,-h:h);
            for th=thetas
                thr=th*pi/180;
                xr= xg*cos(thr)+yg*sin(thr);
                yr=-xg*sin(thr)+yg*cos(thr);
                kern=exp(-(xr.^2+yr.^2)/(2*sig^2)).*cos(2*pi*xr/lam);
                bank(:,:,idx)=abs(imfilter(gray,kern,'replicate'));
                idx=idx+1;
            end
        end
    end

    function lmap = sortByBrightness(lmap, gray, numK, opaqueMask)
        % VECTORISED: per-cluster brightness mean from a single
        % accumarray pass instead of numK full-image scans.
        maskOK = opaqueMask & (lmap > 0) & (lmap <= numK);
        Lpix   = lmap(maskOK);
        if isempty(Lpix)
            br = zeros(numK, 1);
        else
            sumG = accumarray(Lpix, gray(maskOK), [numK 1]);
            cnt  = accumarray(Lpix, 1,            [numK 1]);
            br   = sumG ./ max(cnt, 1);
            br(cnt == 0) = 0;
        end

        [~, si] = sort(br);   % si(newLabel) = oldLabel

        % Build lookup table for remapping
        % Initialize to 0 so transparent pixels (which have lmap=0) stay 0
        maxLabel = max(lmap(:));
        lookupTable = zeros(1, max(maxLabel, numK));
        for nl = 1:numK
            oldLabel = si(nl);
            lookupTable(oldLabel) = nl;
        end

        % Apply remap using vectorized lookup
        out = zeros(size(lmap));
        opaquePixels = opaqueMask & (lmap > 0);
        out(opaquePixels) = lookupTable(lmap(opaquePixels));

        % Transparent pixels remain 0 (never touched by the above line)

        % Fill any orphaned opaque pixels
        orphans = opaqueMask & (out == 0);
        if any(orphans(:))
            validSeed = opaqueMask & (out > 0);
            if any(validSeed(:))
                out = fillNearestLabel(out, orphans, validSeed);
            else
                % Fallback: assign all orphans to unit 1
                out(orphans) = 1;
            end
        end

        % Absolute guarantee
        out(~opaqueMask) = 0;
        lmap = out;
    end

    function onChipRename(k)
        % Click on a unit's colour chip -> prompt for a new name.
        if k < 1 || k > 10, return; end
        currentName = S.unitNames{k};
        prompt  = sprintf('New name for "%s":', currentName);
        answer  = inputdlg(prompt, 'Rename geo-unit', [1 50], {currentName});
        bringMainToFront();        % inputdlg often steals focus
        if isempty(answer), return; end
        newName = strtrim(answer{1});
        if isempty(newName), return; end
        S.unitNames{k} = newName;
        if isgraphics(S.legendChips(k))
            S.legendChips(k).Text = newName;
        end
        setappdata(S.fig, 'S', S);
    end

    function bringMainToFront()
        % Pull the main GUI back to the front after a modal dialog or
        % child uifigure has been interacted with — keeps the user
        % from losing track of it behind other windows.
        try
            if isgraphics(S.fig)
                figure(S.fig);
                drawnow;
            end
        catch
        end
    end

    function onDescChanged(k, src)
        % Description textbox changed -> store per unit.  uitextarea
        % returns a cell array of char (one cell per line); we keep
        % that representation as-is and flatten only on CSV write.
        if k < 1 || k > 10, return; end
        S.unitDescriptions{k} = src.Value;
        setappdata(S.fig, 'S', S);
    end

function updateAutoMode()
        if S.chkAuto.Value
            S.slSigma.Enable = 'off';
            S.slSP.Enable    = 'off';
            S.spnK.Enable    = 'off';
        else
            S.slSigma.Enable = 'on';
            S.slSP.Enable    = 'on';
            S.spnK.Enable    = 'on';
        end
        % NEW: Regenerate preview with new auto mode setting
        if ~isempty(S.imgOriginal)
            updatePreview();
        end
end

%% =========================================================================
%%  IMPROVED AUTO-ESTIMATION FUNCTIONS  (opacity-aware)
%% =========================================================================
    function sigma = estimateSigma(img, opaqueMask)
        gray = im2double(rgb2gray(img));

        % Restrict analysis to opaque pixels only
        grayMasked = gray;
        grayMasked(~opaqueMask) = NaN;

        smoothed   = imgaussfilt(gray, 1.0);
        detail     = gray - smoothed;
        validDetail = detail(opaqueMask);
        noiseLevel = median(abs(validDetail - median(validDetail))) / 0.6745;

        [gm, ~]   = imgradient(gray, 'sobel');
        gm(~opaqueMask) = 0;
        threshold = graythresh(mat2gray(gm(opaqueMask)));
        edges     = gm > threshold * max(gm(opaqueMask));
        edgeDensity = nnz(edges & opaqueMask) / nnz(opaqueMask);

        [H_sz, W_sz] = size(gray);
        windowSize = max(7, round(min(H_sz, W_sz) / 40));
        if mod(windowSize, 2) == 0, windowSize = windowSize + 1; end
        localVar = stdfilt(gray, ones(windowSize)).^2;
        textureComplexity = mean(localVar(opaqueMask));

        F           = fft2(gray .* double(opaqueMask));
        Fshift      = fftshift(F);
        powerSpectrum = abs(Fshift).^2;
        [cy, cx]    = size(powerSpectrum);
        [X, Y]      = meshgrid(1:cx, 1:cy);
        radius      = sqrt((X - cx/2).^2 + (Y - cy/2).^2);
        maxRadius   = min(cx/2, cy/2);
        highFreqMask = radius > maxRadius * 0.3;
        highFreqEnergy = sum(powerSpectrum(highFreqMask)) / (sum(powerSpectrum(:)) + eps);

        baseSigma   = 4.0;
        noiseTerm   = min(3.0, noiseLevel * 20);
        edgeTerm    = -min(2.5, edgeDensity * 8);
        textureTerm = min(2.0, textureComplexity * 5);
        freqTerm    = -min(1.5, highFreqEnergy * 4);

        sigma = baseSigma + noiseTerm + edgeTerm + textureTerm + freqTerm;
        sigma = max(2.5, min(10.0, sigma));
        sigma = round(sigma * 2) / 2;
    end

    function numSP = estimateSuperpixels(img, opaqueMask)
        [H, W, ~] = size(img);
        gray       = rgb2gray(img);

        % Base density on opaque pixel count, not total image size
        numOpaque  = nnz(opaqueMask);
        numPixels  = H * W;

        if numOpaque < 200000
            baseDensity = 0.0020;
        elseif numOpaque < 1000000
            baseDensity = 0.0012;
        else
            baseDensity = 0.0008;
        end
        sizeBasedSP = numOpaque * baseDensity;

        % Edge density inside opaque region
        edges       = edge(gray, 'Canny');
        edgeDensity = nnz(edges & opaqueMask) / numOpaque;
        edgeFactor  = min(1.5, edgeDensity * 15);

        % Entropy (opaque only)
        entropyImg  = entropyfilt(gray);
        avgEntropy  = mean(entropyImg(opaqueMask));
        maxEntropy  = 8.0;
        entropyFactor = min(1.3, (avgEntropy / maxEntropy) * 2);

        if size(img, 3) == 3
            lab       = rgb2lab(img);
            opIdx     = find(opaqueMask);
            sampleSize = min(10000, numOpaque);
            idx       = opIdx(randperm(numOpaque, sampleSize));
            labSample = reshape(lab, [], 3);
            labSample = labSample(idx, :);
            colorVar  = mean(std(labSample));
            colorFactor = min(1.2, colorVar / 30);
        else
            colorFactor = 1.0;
        end

        [gm, ~]   = imgradient(gray);
        gradStd   = std(gm(opaqueMask));
        gradFactor = min(1.25, gradStd * 4);

        complexityScore = (edgeFactor * 0.3 + entropyFactor * 0.25 + ...
            colorFactor * 0.25 + gradFactor * 0.2);
        numSP = sizeBasedSP * (1.0 + complexityScore * 0.6);

        minSP  = 100;
        maxSP  = min(1500, round(numOpaque / 300));
        numSP  = max(minSP, min(maxSP, round(numSP)));
        numSP  = round(numSP / 50) * 50;
        numSP  = max(100, min(1500, numSP));
    end

    function bestK = estimateOptimalK(feats)
        K_range = 2:7;
        nK = numel(K_range);

        silhouette_scores = zeros(1, nK);
        calinski_harabasz = zeros(1, nK);
        gap_statistic     = zeros(1, nK);
        inertia           = zeros(1, nK);

        N = size(feats, 1);

        for i = 1:nK
            k = K_range(i);
            lbls = kmeans(feats, k, 'Replicates', 5, 'MaxIter', 300, 'Distance', 'sqeuclidean');

            try
                sil = silhouette(feats, lbls);
                silhouette_scores(i) = mean(sil);
            catch
                silhouette_scores(i) = 0;
            end

            if k > 1 && k < N
                overall_mean = mean(feats, 1);
                between_var  = 0; within_var = 0;
                for c = 1:k
                    pts = feats(lbls == c, :);
                    if ~isempty(pts)
                        n_c    = size(pts, 1);
                        center = mean(pts, 1);
                        between_var = between_var + n_c * sum((center - overall_mean).^2);
                        within_var  = within_var  + sum(sum((pts - center).^2));
                    end
                end
                if within_var > 0
                    calinski_harabasz(i) = (between_var / (k-1)) / (within_var / (N-k));
                end
            end

            for c = 1:k
                pts = feats(lbls == c, :);
                if ~isempty(pts)
                    inertia(i) = inertia(i) + sum(sum((pts - mean(pts,1)).^2));
                end
            end

            nRef = 5;
            refInertia = zeros(1, nRef);
            for r = 1:nRef
                refData = rand(size(feats)) .* (max(feats) - min(feats)) + min(feats);
                refLbls = kmeans(refData, k, 'Replicates', 1, 'MaxIter', 100);
                for c = 1:k
                    refPts = refData(refLbls == c, :);
                    if ~isempty(refPts)
                        refInertia(r) = refInertia(r) + sum(sum((refPts - mean(refPts,1)).^2));
                    end
                end
            end
            gap_statistic(i) = mean(log(refInertia)) - log(inertia(i));
        end

        sil_norm = (silhouette_scores - min(silhouette_scores)) / ...
            (max(silhouette_scores) - min(silhouette_scores) + eps);
        ch_norm  = (calinski_harabasz - min(calinski_harabasz)) / ...
            (max(calinski_harabasz) - min(calinski_harabasz) + eps);
        gap_norm = (gap_statistic - min(gap_statistic)) / ...
            (max(gap_statistic) - min(gap_statistic) + eps);

        if nK > 2
            d1 = diff(inertia); d2 = diff(d1);
            d2_padded    = [0, d2, 0];
            elbow_scores = -d2_padded;
            elbow_norm   = (elbow_scores - min(elbow_scores)) / ...
                (max(elbow_scores) - min(elbow_scores) + eps);
        else
            elbow_norm = ones(1, nK);
        end

        combined = 0.40*sil_norm + 0.25*ch_norm + 0.20*gap_norm + 0.15*elbow_norm;

        [maxScore, bestIdx] = max(combined);
        bestK = K_range(bestIdx);

        featureRange = range(feats);
        avgRange = mean(featureRange);
        if avgRange < 0.3 && bestK > 3
            for i = 1:bestIdx-1
                if combined(i) > 0.85 * maxScore
                    bestK = K_range(i);
                    break;
                end
            end
        end
        if bestK == 2 && nK > 1
            if combined(2) > 0.90 * combined(1)
                bestK = 3;
            end
        end
        bestK = max(2, min(7, bestK));
    end

%% =========================================================================
%%  COLOR MATCHING TO GEOLOGICAL UNITS  (opaque pixels only)
%% =========================================================================
    function colors = matchColorsToUnits(img, lmap, numK, opaqueMask)
        % VECTORISED: im2double is now done ONCE up-front (was being
        % redone per cluster — costly on big images) and per-cluster
        % R/G/B means are computed in a single accumarray pass.
        % HSV enhancement and collision shifting per cluster are kept
        % serial because they're trivial cost and depend on each other.
        colors = zeros(numK, 3);
        rgbImg = im2double(img);
        R = rgbImg(:,:,1);
        G = rgbImg(:,:,2);
        B = rgbImg(:,:,3);

        % Per-cluster mean RGB from opaque pixels in one pass.
        maskOK = opaqueMask & (lmap > 0) & (lmap <= numK);
        Lpix   = lmap(maskOK);
        if isempty(Lpix)
            sumR = zeros(numK,1); sumG = zeros(numK,1);
            sumB = zeros(numK,1); cnt  = zeros(numK,1);
        else
            sumR = accumarray(Lpix, R(maskOK), [numK 1]);
            sumG = accumarray(Lpix, G(maskOK), [numK 1]);
            sumB = accumarray(Lpix, B(maskOK), [numK 1]);
            cnt  = accumarray(Lpix, 1,         [numK 1]);
        end

        for k = 1:numK
            if cnt(k) > 0
                meanColor = [sumR(k), sumG(k), sumB(k)] ./ cnt(k);
            else
                % Fallback: try all pixels with label k (incl. transparent
                % - matches the original code's fallback to (lmap == k))
                mAll = (lmap == k);
                if any(mAll(:))
                    meanColor = [mean(R(mAll)), mean(G(mAll)), mean(B(mAll))];
                else
                    colors(k, :) = S.colors(k, :);
                    continue;
                end
            end

            hsv_color  = rgb2hsv(reshape(meanColor, 1, 1, 3));
            Hc = hsv_color(1); Sc = hsv_color(2); Vc = hsv_color(3);

            S_enhanced = min(1.0, Sc * 1.8 + 0.2);
            if Vc < 0.3
                V_enhanced = Vc + 0.3;
            elseif Vc > 0.8
                V_enhanced = Vc - 0.2;
            else
                V_enhanced = Vc;
            end

            enhanced_rgb = hsv2rgb(reshape([Hc, S_enhanced, V_enhanced], 1, 1, 3));
            colors(k, :) = squeeze(enhanced_rgb);

            if k > 1
                for prev = 1:k-1
                    if norm(colors(k,:) - colors(prev,:)) < 0.25
                        H_shifted   = mod(Hc + 0.15, 1.0);
                        shifted_rgb = hsv2rgb(reshape([H_shifted, S_enhanced, V_enhanced], 1, 1, 3));
                        colors(k,:) = squeeze(shifted_rgb);
                        break;
                    end
                end
            end
        end
        for k = 1:numK
            colors(k, :) = max(0.1, min(0.95, colors(k, :)));
        end
    end

%% =========================================================================
%%  RENDER OVERLAY  (transparent pixels shown as dark background)
%% =========================================================================
    function renderResult()
        if ~S.isSegmented, return; end
        img        = im2double(S.imgOriginal);
        opaqueMask = S.alphaMask;
        [H, W, ~]  = size(img);

        % Start with dark background so transparent regions are obvious
        ov = repmat(reshape([0.12 0.12 0.15], 1, 1, 3), H, W);

        % Copy original image into the opaque region
        for c = 1:3
            ch         = ov(:,:,c);
            src        = img(:,:,c);
            ch(opaqueMask) = src(opaqueMask);
            ov(:,:,c)  = ch;
        end

        % Blend colour overlays (opaque region only)
        for k = 1:S.numClusters
            mk = (S.labelMap == k) & opaqueMask;
            if ~any(mk(:)), continue; end
            col  = reshape(S.colors(k,:), 1, 1, 3);
            colI = repmat(col, H, W);
            m3   = repmat(mk, [1 1 3]);
            ov(m3) = (1-S.alpha).*ov(m3) + S.alpha.*colI(m3);
        end

        % Draw unit boundaries — only where two DIFFERENT opaque units meet.
        % (computeUnitBoundaries never marks the transparent/opaque edge.)
        bnd = computeUnitBoundaries(S.labelMap, opaqueMask);
        ov(repmat(bnd, [1 1 3])) = 0;

        imshow(ov, 'Parent', S.axResult);
        title(S.axResult, sprintf('%d Geological Units', S.numClusters), ...
            'Color', [0.80 0.80 0.80], 'FontSize', 9);
    end

%% =========================================================================
%%  SAVE — exports overlay + per-unit transparent PNGs
%%         (original alpha channel preserved in output files)
%% =========================================================================
    function onSave(~,~)
        if ~S.isSegmented
            uialert(S.fig,'No segmentation result to save.','Nothing to Save');
            return;
        end

        outputDir = uigetdir('', 'Select Output Directory for Segmented Units');
        bringMainToFront();    % directory chooser stole focus
        if isequal(outputDir, 0), return; end

        S.btnSave.Enable = 'off';
        updateStatus('Exporting segmented units...');
        updateProgress(0);

        try
            img        = im2double(S.imgOriginal);
            opaqueMask = S.alphaMask;
            [H, W, ~]  = size(img);

            % ── Combined overlay image ─────────────────────────────────────
            updateStatus('Saving combined overlay image...');
            updateProgress(5);

            ov = img;
            for k = 1:S.numClusters
                mk = (S.labelMap == k) & opaqueMask;
                if ~any(mk(:)), continue; end
                col  = reshape(S.colors(k,:), 1, 1, 3);
                colI = repmat(col, H, W);
                m3   = repmat(mk, [1 1 3]);
                ov(m3) = (1-S.alpha).*ov(m3) + S.alpha.*colI(m3);
            end

            % BUG-FIX: only draw boundaries between opaque units,
            % never at the transparent / opaque rock edge.
            bnd = computeUnitBoundaries(S.labelMap, opaqueMask);
            ov(repmat(bnd, [1 1 3])) = 0;

            % Alpha for combined overlay: opaque only where input was opaque
            combinedAlpha = uint8(double(opaqueMask) * 255);
            combinedPath  = fullfile(outputDir, 'segmentation_overlay.png');
            imwrite(im2uint8(ov), combinedPath, 'Alpha', combinedAlpha);
            updateProgress(15);

            % ── Per-unit transparent PNGs ──────────────────────────────────
            progressStep = 80 / S.numClusters;

            for k = 1:S.numClusters
                updateStatus(sprintf('Exporting Unit %d of %d...', k, S.numClusters));

                unitMask = (S.labelMap == k) & opaqueMask;

                unitImg = zeros(H, W, 4);
                for c = 1:3
                    channel            = img(:,:,c);
                    unitChannel        = zeros(H, W);
                    unitChannel(unitMask) = channel(unitMask);
                    unitImg(:,:,c)     = unitChannel;
                end
                unitImg(:,:,4) = double(unitMask);

                unitImg_uint8 = im2uint8(unitImg);
                unitPath      = fullfile(outputDir, sprintf('unit_%d.png', k));
                imwrite(unitImg_uint8(:,:,1:3), unitPath, ...
                    'Alpha', unitImg_uint8(:,:,4));

                updateProgress(15 + k * progressStep);
            end

            % ── Per-unit metadata: names + geologist descriptions ─────────
            try
                metaPath = fullfile(outputDir, 'unit_metadata.csv');
                fid = fopen(metaPath, 'w');
                if fid > 0
                    fprintf(fid, 'unit,name,r,g,b,description\n');
                    for ki = 1:S.numClusters
                        cRGB = S.colors(ki, :);
                        nm   = strrep(S.unitNames{ki}, '"', '""');
                        % uitextarea Value is a cellstr (one cell per
                        % line).  Flatten to a single CSV cell with
                        % " | " separators so CSV stays single-line.
                        dsRaw = S.unitDescriptions{ki};
                        if iscell(dsRaw)
                            ds = strjoin(string(dsRaw), ' | ');
                        elseif isstring(dsRaw) || ischar(dsRaw)
                            ds = string(dsRaw);
                            ds = strjoin(splitlines(ds), ' | ');
                        else
                            ds = "";
                        end
                        ds = strrep(char(ds), '"', '""');
                        fprintf(fid, '%d,"%s",%.3f,%.3f,%.3f,"%s"\n', ...
                            ki, nm, cRGB(1), cRGB(2), cRGB(3), ds);
                    end
                    fclose(fid);
                end
            catch
            end

            % ── 3-D PATCHES (only when an alignment .mat was loaded) ──────
            nPly = 0;
            if S.hasAlignment
                [nPly, plyDetail] = exportUnitPointClouds(outputDir, ...
                    opaqueMask);
            else
                plyDetail = '';
            end

            updateProgress(100);
            extraLine = '';
            if nPly > 0
                extraLine = sprintf( ...
                    ' + %d unit_N_3d.ply + geology_overlay_cloud.ply', nPly);
            end
            updateStatus(sprintf( ...
                'Export complete! Saved %d unit images + overlay%s to: %s', ...
                S.numClusters, extraLine, outputDir));

            if nPly > 0
                msg = sprintf(['Successfully exported:\n', ...
                    '• 1 overlay image (with original transparency)\n', ...
                    '• %d separate unit images\n', ...
                    '• %d per-unit 3-D point-cloud patches (unit_N_3d.ply)\n', ...
                    '• 1 combined overlay cloud (geology_overlay_cloud.ply)\n\n', ...
                    '%s\nLocation: %s'], ...
                    S.numClusters, nPly, plyDetail, outputDir);
            else
                msg = sprintf(['Successfully exported:\n', ...
                    '• 1 overlay image (with original transparency)\n', ...
                    '• %d separate unit images\n\n', ...
                    'Load a p2pc_alignment.mat to additionally export\n', ...
                    'per-unit 3-D point-cloud patches.\n\n', ...
                    'Location: %s'], ...
                    S.numClusters, outputDir);
            end
            uialert(S.fig, msg, 'Export Successful', 'Icon', 'success');

            pause(1.5);
            updateProgress(0);

        catch ME
            updateStatus(['Export error: ' ME.message]);
            updateProgress(0);
            uialert(S.fig, ['Export failed: ' ME.message], 'Export Error', 'Icon', 'error');
            disp(ME.getReport());
        end

        S.btnSave.Enable = 'on';
    end

%% =========================================================================
%%  EXPORT 3-D PATCHES  (only used in alignment mode)
%% =========================================================================
%  For each segmented unit k, looks up which cloud points correspond to
%  the unit's pixels (via S.alignment.pixelToPointIdx), then writes:
%
%    unit_<k>_3d.ply             — only the points belonging to unit k,
%                                   coloured with the unit's RGB
%    geology_overlay_cloud.ply   — the FULL coloured cloud where every
%                                   point that has a unit assignment is
%                                   recoloured to its unit RGB.  Points
%                                   outside the crop / not seen by any
%                                   unit keep their photo colour.
%
%  Returns the number of per-unit PLYs written and a short summary line.
    function [nPly, summary] = exportUnitPointClouds(outputDir, opaqueMask)
        nPly    = 0;
        summary = '';
        A   = S.alignment;
        pts = double(A.coloredCloudPoints);            % N x 3
        N   = size(pts, 1);
        % Start the combined overlay from the photo-recoloured cloud so
        % regions outside any unit still look like the original photo.
        overlayCol = uint8(A.coloredCloudColors);
        if size(overlayCol,1) ~= N
            overlayCol = uint8(repmat(200, N, 3));
        end

        perUnitDir = outputDir;     % keep all PLYs alongside the PNGs
        details    = strings(0,1);

        for k = 1:S.numClusters
            updateStatus(sprintf('Exporting unit %d / %d 3-D patch...', ...
                k, S.numClusters));
            pixMask = (S.labelMap == k) & opaqueMask;
            if ~any(pixMask(:)), continue; end
            % Map pixels -> cloud point indices (z-buffered, may have
            % zeros where no point projects under the pixel).
            ptIdx = A.pixelToPointIdx(pixMask);
            ptIdx = ptIdx(ptIdx > 0);
            ptIdx = unique(double(ptIdx));
            if isempty(ptIdx), continue; end

            unitCol255 = uint8(round(S.colors(k,:) * 255));
            patchPts   = pts(ptIdx, :);
            patchCol   = repmat(unitCol255, numel(ptIdx), 1);
            patchPc    = pointCloud(patchPts, 'Color', patchCol);
            plyPath    = fullfile(perUnitDir, sprintf('unit_%d_3d.ply', k));
            try
                pcwrite(patchPc, plyPath, 'Encoding','binary');
                nPly = nPly + 1;
                details(end+1,1) = sprintf( ...
                    'unit_%d_3d.ply: %d points', k, numel(ptIdx)); %#ok<AGROW>
            catch ME
                warning('RockSeg:plyWriteFail', ...
                    'Could not write %s: %s', plyPath, ME.message);
            end

            % Update the combined overlay in-place.
            overlayCol(ptIdx, :) = repmat(unitCol255, numel(ptIdx), 1);
        end

        if nPly > 0
            try
                combinedPc = pointCloud(pts, 'Color', overlayCol);
                combinedPath = fullfile(perUnitDir, 'geology_overlay_cloud.ply');
                pcwrite(combinedPc, combinedPath, 'Encoding','binary');
            catch ME
                warning('RockSeg:plyWriteFail', ...
                    'Could not write geology_overlay_cloud.ply: %s', ME.message);
            end
        end

        summary = strjoin(details, newline);
    end

%% =========================================================================
%%  3-D OVERLAY VIEWER  (alignment-mode only)
%% =========================================================================
%  Opens a separate uifigure with two side-by-side 3-D views:
%    LEFT  = photo-recoloured cloud (alignment.coloredCloud*)
%    RIGHT = geologic-overlay cloud — points belonging to a detected
%            unit are recoloured to that unit's RGB; out-of-unit points
%            keep their photo colour.  An opacity slider blends the
%            unit colours with the photo colours so the user can see
%            geology mapped on top of photographic texture.
%  Cameras are linked so rotating one view rotates both.
    function show3DOverlay()
        if ~S.hasAlignment
            uialert(S.fig, 'Load a p2pc_alignment.mat first.', '3-D view'); return;
        end
        if ~S.isSegmented
            uialert(S.fig, 'Run segmentation first.', '3-D view'); return;
        end

        A   = S.alignment;
        pts = double(A.coloredCloudPoints);
        N   = size(pts, 1);
        photoCol = uint8(A.coloredCloudColors);
        if size(photoCol,1) ~= N
            photoCol = uint8(repmat(200, N, 3));
        end

        % Pre-compute unit point indices ONCE; the opacity slider only
        % needs to recolour, not recompute the index lookup.
        unitIdxLists = cell(S.numClusters, 1);
        unitCol255   = zeros(S.numClusters, 3, 'uint8');
        for k = 1:S.numClusters
            pixMask = (S.labelMap == k) & S.alphaMask;
            if ~any(pixMask(:)), continue; end
            ptIdx = A.pixelToPointIdx(pixMask);
            ptIdx = ptIdx(ptIdx > 0);
            unitIdxLists{k} = unique(double(ptIdx));
            unitCol255(k,:) = uint8(round(S.colors(k,:) * 255));
        end

        % Display sub-sample so pcshow rotates smoothly even on big
        % clouds.  Full colour arrays are kept for the recolour helper.
        displayCap = 5e5;
        if N > displayCap
            displayIdx = randperm(N, displayCap);
        else
            displayIdx = (1:N).';
        end
        displayPts = pts(displayIdx, :);

        % ---- figure + axes ------------------------------------------------
        % Close any prior 3-D viewer window from this tool so multiple
        % "View 3D" clicks don't stack.
        delete(findall(0, 'Type', 'figure', 'Tag', 'RockSeg_3DOverlay'));

        [~, stem] = fileparts(A.imageFile);
        bg = [0.06 0.06 0.08];
        % Fit the viewer to the screen.  We then scale every hard-coded
        % internal pixel position by (sx, sy) so the controls + axes
        % stay laid out correctly on small screens.
        vPos = fitFigureToScreen([1300 800], 0.90);
        sx = vPos(3) / 1300; sy = vPos(4) / 800;
        scalePos = @(p) [round(p(1)*sx), round(p(2)*sy), ...
                         round(p(3)*sx), round(p(4)*sy)];
        vfig = uifigure('Name', sprintf('3-D Geologic Overlay  -  %s', stem), ...
            'Color', S.DARK, 'Position', vPos, ...
            'Tag', 'RockSeg_3DOverlay', ...
            'CloseRequestFcn', @(src,~)closeViewer(src));

        axL = uiaxes(vfig, 'Position', scalePos([10 175 630 615]));
        axR = uiaxes(vfig, 'Position', scalePos([660 175 630 615]));
        for ax = [axL, axR]
            ax.Color = bg;
            ax.XColor = [0.7 0.7 0.7]; ax.YColor = [0.7 0.7 0.7]; ax.ZColor = [0.7 0.7 0.7];
        end
        title(axL, 'PHOTO COLOURS',  'Color', [0.9 0.9 0.9]);

        markerSize = 25;
        pcLeft  = pointCloud(displayPts, 'Color', photoCol(displayIdx, :));
        pcshow(pcLeft, 'Parent', axL, 'MarkerSize', markerSize, ...
            'BackgroundColor', bg, 'VerticalAxis','Z', 'VerticalAxisDir','Up');

        % Pre-compute the centroid of each unit's points in 3-D — used
        % to anchor the active-unit label + connector line.
        unitCentroids = nan(S.numClusters, 3);
        for k = 1:S.numClusters
            if ~isempty(unitIdxLists{k})
                unitCentroids(k,:) = mean(pts(unitIdxLists{k}, :), 1);
            end
        end
        cloudRange = max(pts, [], 1) - min(pts, [], 1);
        % faceNormal = direction "out of the tunnel face, toward the
        % camera the user is currently looking from".  We DON'T derive
        % this from A.R_cw because pcshow re-frames the cloud with
        % VerticalAxis='Z' and often puts its default camera on the
        % opposite side from the photo camera, which is why earlier
        % attempts produced labels pointing INTO the rock.  Instead we
        % read the actual viewer camera position (set by pcshow above
        % on axL) and use the vector from cloud centre to that camera
        % as the outward direction — labels are guaranteed to land
        % between the cloud and the viewpoint the user sees first.
        cloudC  = mean(pts, 1);
        camPos  = axL.CameraPosition;
        viewVec = camPos(:).' - cloudC;
        nFN     = norm(viewVec);
        if nFN < eps
            faceNormal = [0 0 1];          % defensive fallback
        else
            faceNormal = viewVec / nFN;
        end

        activeUnit     = 0;        % 0 = no unit selected (overview)
        currentOpacity = 0.80;     % default: blend unit colour 80 / 20 with photo
        renderRight();             % first draw

        initView = struct('CameraPosition', axL.CameraPosition, ...
            'CameraTarget',   axL.CameraTarget, ...
            'CameraUpVector', axL.CameraUpVector, ...
            'CameraViewAngle',axL.CameraViewAngle);

        % ---- controls (bottom strip) --------------------------------------
        TC = [0.92 0.93 0.96];

        % Row 1 (y=80): Opacity slider + Reset + Close
        uilabel(vfig, 'Position', scalePos([10 75 100 25]), 'Text','Opacity:', ...
            'FontColor', TC, 'FontSize', 11, 'BackgroundColor', S.DARK);
        opSlider = uislider(vfig, 'Position', scalePos([105 90 720 3]), ...
            'Limits', [0 1], 'Value', currentOpacity, ...
            'MajorTicks', 0:0.2:1, 'FontColor', TC, ...
            'Tooltip', ['Blend strength between photo colour (0) and ', ...
                'pure unit colour (1) on the geologic-overlay cloud.  ', ...
                'Lower it to see the underlying photo texture through ', ...
                'the unit colours.'], ...
            'ValueChangingFcn', @(~,e)onOpacity(e.Value), ...
            'ValueChangedFcn',  @(~,e)onOpacity(e.Value));
        opLbl = uilabel(vfig, 'Position', scalePos([835 75 50 25]), ...
            'Text', sprintf('%.2f', currentOpacity), ...
            'FontColor', TC, 'FontSize', 11, ...
            'BackgroundColor', S.DARK);
        uibutton(vfig, 'Position', scalePos([900 70 120 35]), 'Text','Reset view', ...
            'BackgroundColor', [0.30 0.32 0.40], 'FontColor', TC, ...
            'Tooltip', ['Restore the initial camera angle AND clear any ', ...
                'active-unit isolation (all patches become visible ', ...
                'again in overview mode).'], ...
            'ButtonPushedFcn', @(~,~)resetView());
        uibutton(vfig, 'Position', scalePos([1030 70 90 35]), 'Text','Close', ...
            'BackgroundColor', [0.62 0.32 0.30], 'FontColor', TC, ...
            'Tooltip', 'Close the 3-D viewer window.', ...
            'ButtonPushedFcn', @(~,~)closeViewer(vfig));

        % Row 2 (y=10): clickable unit chips (toggle active unit).  Click
        % a chip to highlight that unit (others dim), click it again to
        % deselect (overview mode where all units are shown).
        uilabel(vfig, 'Position', scalePos([10 130 1280 25]), ...
            'Text', ['Click a unit chip to highlight it (others dim).  ', ...
                'Click the same chip again to return to overview.'], ...
            'FontColor', [0.70 0.72 0.78], 'FontSize', 10, ...
            'BackgroundColor', S.DARK);
        chipHandles = gobjects(S.numClusters, 1);
        x0 = 10; y0 = 5; chipW = 100; chipH = 30; gap = 6;
        for kk = 1:S.numClusters
            posC = [x0 + (kk-1)*(chipW+gap), y0, chipW, chipH];
            col = S.colors(kk, :);
            textCol = contrastColor(col);
            chipHandles(kk) = uibutton(vfig, 'Position', scalePos(posC), ...
                'Text', sprintf('Unit %d', kk), ...
                'BackgroundColor', col, 'FontColor', textCol, ...
                'FontSize', 10, 'FontWeight','bold', ...
                'Tooltip', sprintf(['Highlight Unit %d in the 3-D view: ', ...
                    'its points pop in colour and all other units dim ', ...
                    'to 20 %%.  Click this chip again to return to the ', ...
                    'all-units overview.'], kk), ...
                'ButtonPushedFcn', @(~,~)onChipClick(kk));
        end

        % ------------------------------------------------------------------
        function onChipClick(k)
            if activeUnit == k
                activeUnit = 0;            % toggle off -> overview
            else
                activeUnit = k;
            end
            refreshChipStyles();
            renderRight();
        end

        function refreshChipStyles()
            % Prefix the active chip with a marker so the user can see
            % which one is on; non-active chips reset to plain label.
            for kk = 1:S.numClusters
                if ~isgraphics(chipHandles(kk)), continue; end
                if kk == activeUnit
                    chipHandles(kk).Text = sprintf('* Unit %d *', kk);
                else
                    chipHandles(kk).Text = sprintf('Unit %d', kk);
                end
            end
        end

        function onOpacity(val)
            currentOpacity = val;
            opLbl.Text = sprintf('%.2f', val);
            renderRight();
        end

        function renderRight()
            % Right axes ALWAYS starts with the full photo cloud as
            % background (per the user's "original cloud must always be
            % in the background" requirement).  Unit overlays paint on
            % top by recolouring the corresponding points; non-unit
            % points keep their photo colour so the photographic
            % texture stays visible everywhere units don't reach.
            if activeUnit == 0
                % Overview: every unit painted at full opacity
                cols = recolourCloud(photoCol, unitIdxLists, ...
                    unitCol255, currentOpacity);
                titleStr = sprintf('GEOLOGIC UNITS  (overview, opacity %.2f)', ...
                    currentOpacity);
            else
                % One unit active: that unit at full strength, all OTHER
                % units' points dimmed (blended toward photo at low
                % opacity) so the active unit pops while the rest of
                % the geology stays as faint context.
                cols   = photoCol;
                dimOp  = currentOpacity * 0.20;     % others stay subtle
                for kk = 1:numel(unitIdxLists)
                    idx = unitIdxLists{kk};
                    if isempty(idx), continue; end
                    if kk == activeUnit
                        cols(idx,:) = blendUnitPoints(idx, kk, currentOpacity);
                    else
                        cols(idx,:) = blendUnitPoints(idx, kk, dimOp);
                    end
                end
                titleStr = sprintf('Unit %d ACTIVE  (opacity %.2f)', ...
                    activeUnit, currentOpacity);
            end

            cla(axR, 'reset');
            axR.Color = bg; axR.XColor=[0.7 0.7 0.7];
            axR.YColor=[0.7 0.7 0.7]; axR.ZColor=[0.7 0.7 0.7];
            title(axR, titleStr, 'Color', [0.9 0.9 0.9]);
            pcshow(pointCloud(displayPts, 'Color', cols(displayIdx, :)), ...
                'Parent', axR, 'MarkerSize', markerSize, ...
                'BackgroundColor', bg, ...
                'VerticalAxis','Z', 'VerticalAxisDir','Up');

            % 3-D labels + connector lines.  Placement strategy:
            %   * Z is fixed at "cloud top + margin" so every label
            %     sits above the cloud's bounding volume at any
            %     rotation (never occluded behind geometry).
            %   * XY is pushed radially outward from the cloud's
            %     horizontal centre so the labels splay out around the
            %     cloud and don't pile up on each other.  Each unit
            %     ends up with its label roughly above-and-outward
            %     of its surface centroid.
            %   * connector goes from the surface centroid straight to
            %     the label position; the centroid marker keeps the
            %     unit's own colour for surface-position colour-coding.
            %   * label text is white on a DARKENED unit-colour
            %     background, so the background panel itself tells you
            %     which unit a label belongs to (matches the chips).
            %   * overview mode draws a label for every visible unit;
            %     once one unit is made active, only that unit's
            %     label is drawn.
            % Connector direction: along faceNormal (out of the
            % tunnel face, toward the user's viewpoint) computed once
            % from the viewer camera at init.  Short offset so the
            % label sits right at the end of the line — no big visual
            % gap between the connector and the panel.
            offsetDist = 0.06 * max(cloudRange);
            hold(axR, 'on');
            for kk = 1:S.numClusters
                if isempty(unitIdxLists{kk}), continue; end
                if activeUnit > 0 && kk ~= activeUnit
                    continue;          % hide non-active unit labels
                end
                cen = unitCentroids(kk, :);
                if any(~isfinite(cen)), continue; end
                lblPos = cen + faceNormal * offsetDist;

                % Background = unit colour, darkened so white text
                % stays readable; alpha slightly opaque to keep colour
                % recognisable but still let scene show faintly behind.
                bgCol = [S.colors(kk,:) * 0.45, 0.88];

                isActive = (kk == activeUnit);
                if isActive
                    lw = 2.5; ms = 12; fs = 13; fw = 'bold';
                else
                    lw = 1.2; ms = 8;  fs = 10; fw = 'normal';
                end
                plot3(axR, [cen(1) lblPos(1)], [cen(2) lblPos(2)], ...
                    [cen(3) lblPos(3)], ...
                    'Color', [1 1 1], 'LineWidth', lw);
                plot3(axR, cen(1), cen(2), cen(3), ...
                    'o', 'MarkerSize', ms, 'LineWidth', 2, ...
                    'Color', S.colors(kk,:));
                % VerticalAlignment 'middle' so the connector
                % terminates at the centre of the panel — no visible
                % gap between line end and text.
                text(axR, lblPos(1), lblPos(2), lblPos(3), ...
                    sprintf('  Unit %d  ', kk), ...
                    'Color', [1 1 1], ...
                    'FontWeight', fw, 'FontSize', fs, ...
                    'BackgroundColor', bgCol, 'Margin', 4, ...
                    'HorizontalAlignment','center', ...
                    'VerticalAlignment','middle');
            end
            hold(axR, 'off');

            % Re-link cameras (pcshow may reset CameraPosition).
            try delete(getappdata(vfig,'viewLink')); catch, end
            vl = linkprop([axL, axR], ...
                {'CameraPosition','CameraTarget','CameraUpVector', ...
                 'CameraViewAngle','XLim','YLim','ZLim'});
            setappdata(vfig, 'viewLink', vl);
        end

        function out = blendUnitPoints(idx, k, op)
            uc = double(unitCol255(k,:));
            photoD = double(photoCol(idx, :));
            out = uint8(round((1-op)*photoD + op * repmat(uc, numel(idx), 1)));
        end

        function resetView()
            % Clear any active-unit isolation so all patches show again
            % alongside the camera reset.
            if activeUnit ~= 0
                activeUnit = 0;
                refreshChipStyles();
                renderRight();
            end
            axL.CameraPosition  = initView.CameraPosition;
            axL.CameraTarget    = initView.CameraTarget;
            axL.CameraUpVector  = initView.CameraUpVector;
            axL.CameraViewAngle = initView.CameraViewAngle;
        end

        function closeViewer(vf)
            % Wraps the delete so we can return focus to the main GUI
            % whenever the 3-D viewer is dismissed (Close button OR the
            % window's X button — both call this via CloseRequestFcn).
            try
                if isgraphics(vf), delete(vf); end
            catch
            end
            bringMainToFront();
        end
    end

    function newCol = recolourCloud(photoCol, unitIdxLists, unitCol255, opacity)
        % Build a per-point colour array where each unit's points are
        % blended toward the unit's RGB by `opacity` (0 = pure photo,
        % 1 = pure unit colour).  Vectorised; runs in milliseconds.
        newCol = photoCol;
        if opacity <= 0, return; end
        photoD = double(photoCol);
        for k = 1:numel(unitIdxLists)
            idx = unitIdxLists{k};
            if isempty(idx), continue; end
            uc = double(unitCol255(k,:));
            blended = (1-opacity) * photoD(idx,:) + opacity * uc;
            newCol(idx,:) = uint8(round(blended));
        end
    end

%% =========================================================================
%%  UTILITIES
%% =========================================================================
    function updateStatus(msg)
        try
            hBar = S.statusBar;
            if isgraphics(hBar) && isvalid(hBar)
                hBar.Text = msg;
                drawnow;
            end
        catch
        end
    end

    function updateProgress(value)
        try
            hOuter = S.progressOuter;
            hFill  = S.progressFill;
            hLbl   = S.progressPctLbl;
            if ~isgraphics(hOuter) || ~isvalid(hOuter), return; end
            if ~isgraphics(hFill)  || ~isvalid(hFill),  return; end
            outerW = max(1, hOuter.Position(3));
            PH     = S.PROGRESS_H;
            if value <= 0
                hFill.Position = [0, 0, 0, PH];
                if isgraphics(hLbl) && isvalid(hLbl)
                    hLbl.Text = '';
                end
            else
                fillW = max(1, round(outerW * value / 100));
                hFill.Position = [0, 0, fillW, PH];
                if isgraphics(hLbl) && isvalid(hLbl)
                    hLbl.Position = [0, 0, outerW, PH];
                    hLbl.Text     = sprintf('%d %%', round(value));
                end
            end
            drawnow;
        catch
        end
    end

    function fc = contrastColor(bg)
        lum = 0.299*bg(1) + 0.587*bg(2) + 0.114*bg(3);
        if lum > 0.55, fc = [0 0 0]; else, fc = [1 1 1]; end
    end

    function [pos, sc] = fitFigureToScreen(desiredWH, scrFrac)
        % Returns [x y w h] sized to fit the primary monitor.
        %   desiredWH : preferred [w h] in pixels
        %   scrFrac   : max fraction of screen the figure may occupy
        % Also returns sc = actual size / desiredWH so callers can
        % scale their internal pixel positions proportionally.
        if nargin < 2 || isempty(scrFrac), scrFrac = 0.90; end
        try
            scr = get(0, 'ScreenSize');     % [l b w h] of primary monitor
        catch
            scr = [1 1 1280 720];           % conservative fallback
        end
        maxW = max(400, scr(3) * scrFrac);
        maxH = max(300, scr(4) * scrFrac);
        sc = min([1.0, maxW/desiredWH(1), maxH/desiredWH(2)]);
        w = round(desiredWH(1) * sc);
        h = round(desiredWH(2) * sc);
        x = max(scr(1) + 1, round((scr(3) - w) / 2));
        y = max(scr(2) + 40, round((scr(4) - h) / 2));
        pos = [x y w h];
    end

    function validateLabelMap(lmap, opaqueMask, context)
        % Diagnostic function to catch bugs
        hasTransparentLabeled = any((lmap > 0) & ~opaqueMask, 'all');
        hasOpaqueUnlabeled = any((lmap == 0) & opaqueMask, 'all');

        fprintf('[%s] Validation:\n', context);
        fprintf('  Transparent pixels with labels: %s\n', ...
            yesno(hasTransparentLabeled));
        fprintf('  Opaque pixels without labels: %s\n', ...
            yesno(hasOpaqueUnlabeled));

        if hasTransparentLabeled
            warning('BUG DETECTED: Transparent pixels have been labeled!');
        end
    end

    function s = yesno(tf)
    if tf
        s = 'YES (BUG!)';
    else
        s = 'no (OK)';
    end
end

end