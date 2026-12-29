% =========================================================================
% ECG_HACKZEE LIVE CLINICAL DASHBOARD (v3)
% Needs ecg_lstm_model.mat from train_ecg_model.m (v2).
% Optional: put heart.stl in this folder to use a real heart model.
% v3 adds clinical-grade PDF report with patient info dialog.
% =========================================================================
clear; clc; close all;


%% ---------------- 1. CONFIG ----------------
portName = "COM3";  baudRate = 115200;
demoMode = false;                  % true = built-in ECG simulator
fs       = 250;                   % ECG sample rate (Hz) - match your ESP32
winSec   = 4;  maxPoints = fs*winSec;


modelFile = "ecg_lstm_model.mat";
if ~exist(modelFile,"file")
    error("Model file '%s' not found. Run train_ecg_model.m first.", modelFile);
end
M = load(modelFile);
net = M.net;
cls = string(net.Layers(end).Classes);            % true output order (alphabetical)
seqLen = 30;     if isfield(M,"seqLen"),     seqLen = M.seqLen;         end
inputScale = 1;  if isfield(M,"inputScale"), inputScale = M.inputScale; end
disp("AI model loaded.");


s = [];
if ~demoMode
    try
        s = serialport(portName, baudRate);
        configureTerminator(s,"LF"); flush(s);
        disp("Connected to ESP32 on " + portName);
    catch ME
        warning("Serial failed (%s). Switching to demo mode.", ME.message);
        demoMode = true;
    end
end


%% ---------------- 2. UI ----------------
bgc = [0.05 0.06 0.09];  panelc = [0.09 0.11 0.15];
fig = figure('Name','ECG_HACKZEE Clinical Intelligence Dashboard','NumberTitle','off', ...
             'Position',[40 40 1450 920],'Color',bgc);
setappdata(fig,'scenario',4);
setappdata(fig,'sess',struct('ecg',[],'bpm',[],'label',"Calibrating",'fs',fs,'rr',[]));


hBanner = uicontrol(fig,'Style','text','Units','normalized','Position',[0 0.945 1 0.055], ...
    'String','','FontSize',14,'FontWeight','bold','ForegroundColor','w','BackgroundColor',[0 0.45 0.2]);


% --- ECG ---
axECG = axes('Parent',fig,'Position',[0.045 0.56 0.46 0.33]);
tAxis = (-maxPoints+1:0)'/fs;
hold(axECG,'on');
pECG   = plot(axECG,tAxis,zeros(maxPoints,1),'Color',[0.1 0.9 0.5],'LineWidth',1.4);
pPeaks = plot(axECG,nan,nan,'o','MarkerSize',7,'MarkerFaceColor',[1 0.25 0.25],'MarkerEdgeColor','w','LineStyle','none');
hold(axECG,'off');
styleAx(axECG,'Live ECG & R-Peak Detection');
xlabel(axECG,'Time (s)','Color','w'); ylabel(axECG,'Voltage (mV)','Color','w');
xlim(axECG,[-winSec 0]); ylim(axECG,[-0.6 3.2]);


% --- 3D heart ---
disp("Building 3D heart model (a few seconds)...");
axHeart = axes('Parent',fig,'Position',[0.52 0.49 0.25 0.40]);
[F,V,C0] = createHeartMesh();
hgt = hgtransform('Parent',axHeart);
hHeart = patch('Parent',hgt,'Faces',F,'Vertices',V,'FaceVertexCData',C0,'FaceColor','interp', ...
    'EdgeColor','none','FaceLighting','gouraud','AmbientStrength',0.35,'DiffuseStrength',0.85, ...
    'SpecularStrength',0.6,'SpecularExponent',20,'SpecularColorReflectance',0.8);
light('Parent',axHeart,'Position',[-1 -2 2],'Style','infinite','Color',[1 0.96 0.9]);
light('Parent',axHeart,'Position',[2 -1 0.5],'Style','infinite','Color',[0.3 0.36 0.6]);
light('Parent',axHeart,'Position',[0 2 1],'Style','infinite','Color',[0.5 0.2 0.2]);
axis(axHeart,'equal'); axis(axHeart,'tight'); axis(axHeart,'vis3d'); axis(axHeart,'off');
set(axHeart,'Projection','perspective'); view(axHeart,[0 12]);
title(axHeart,'3D Cardiac Motion','Color','w','FontSize',11,'FontWeight','bold');


% --- class probabilities ---
axProb = axes('Parent',fig,'Position',[0.81 0.58 0.17 0.30]);
hBars = barh(axProb,1:numel(cls),zeros(numel(cls),1));
hBars.FaceColor = 'flat';
cmap = zeros(numel(cls),3);
for i = 1:numel(cls), [~,~,~,~,~,cmap(i,:)] = labelStyle(cls(i)); end
hBars.CData = cmap;
styleAx(axProb,'AI Class Probabilities');
set(axProb,'YTick',1:numel(cls),'YTickLabel',cellfun(@niceName,cellstr(cls),'UniformOutput',false),'YDir','reverse');
xlim(axProb,[0 1]);


% --- FFT ---
axFFT = axes('Parent',fig,'Position',[0.045 0.10 0.30 0.33]);
pFFT = plot(axFFT,nan,nan,'Color',[0.8 0.3 0.95],'LineWidth',1.3);
styleAx(axFFT,'Live Frequency Spectrum');
xlabel(axFFT,'Frequency (Hz)','Color','w'); ylabel(axFFT,'Magnitude','Color','w');
xlim(axFFT,[0 40]);


% --- Poincare ---
axHRV = axes('Parent',fig,'Position',[0.385 0.10 0.21 0.33]);
hold(axHRV,'on');
pId  = plot(axHRV,[0 1],[0 1],'--','Color',[0.45 0.5 0.55]);
pHRV = plot(axHRV,nan,nan,'.','MarkerSize',14,'Color',[0 0.9 0.75]);
hold(axHRV,'off');
styleAx(axHRV,'HRV Poincar\''e Plot');
title(axHRV,'HRV Poincaré Plot','Color','w','FontSize',11,'FontWeight','bold');
xlabel(axHRV,'RR_{n} (ms)','Color','w'); ylabel(axHRV,'RR_{n+1} (ms)','Color','w');


% --- stats panel ---
uicontrol(fig,'Style','text','Units','normalized','Position',[0.62 0.435 0.36 0.03], ...
    'String','SESSION VITALS, HRV & RISK INDEX','BackgroundColor',bgc,'ForegroundColor','w', ...
    'FontWeight','bold','FontSize',11);
hStats = uicontrol(fig,'Style','text','Units','normalized','Position',[0.62 0.10 0.36 0.33], ...
    'BackgroundColor',panelc,'ForegroundColor',[0.85 0.95 1],'HorizontalAlignment','left', ...
    'FontName','FixedWidth','FontSize',11,'String','Initializing...');


% --- controls ---
uicontrol(fig,'Style','pushbutton','Units','normalized','Position',[0.045 0.02 0.16 0.05], ...
    'String','Export Clinical Session','BackgroundColor',[0 0.6 0.5],'ForegroundColor','w', ...
    'FontWeight','bold','Callback',@(~,~) exportSession(fig));
hScen = uicontrol(fig,'Style','popupmenu','Units','normalized','Position',[0.22 0.02 0.20 0.05], ...
    'String',{'1  Normal (75 BPM)','2  Bradycardia (45)','3  Tachycardia (125)','4  Arrhythmia (irregular)'}, ...
    'Value',4,'Callback',@(src,~) setappdata(fig,'scenario',src.Value));
if ~demoMode, set(hScen,'Enable','off'); end


%% ---------------- 3. STATE ----------------
sampleCount = 0;  ecgBuf = zeros(maxPoints,1);
det = struct('base',0,'amp',0,'a1',0,'a2',0,'r1',0,'lastPk',-inf);
gen = struct('tb',0.5,'rrCur',0.5,'pvc',false);
peakAbs = [];  peakVal = [];  rr = [];  bpmWin = [];  beatBpm = [];
bpmShown = 0;  tLastBeat = -10;
sessEcg = [];  sessBpm = [];
cachedLabel = "Calibrating";  lastLabel = "";  lastBanner = "";
probs = zeros(numel(cls),1);
lastScen = 4;  frame = 0;  tStart = tic;


disp("Dashboard running. Close the window to generate the PDF report.");


%% ---------------- 4. MAIN LOOP ----------------
while ishandle(fig)
    t = toc(tStart);  frame = frame + 1;
    scen = getappdata(fig,'scenario');
    newBeat = false;  leadsOff = false;


    if scen ~= lastScen                         % scenario switched: restart analysis
        lastScen = scen;  bpmWin = [];  rr = [];  cachedLabel = "Calibrating";
        set(pHRV,'XData',nan,'YData',nan);
    end


    % ---- acquire samples ----
    if demoMode
        nNew = min(max(floor(t*fs) - sampleCount, 0), fs);
        newS = zeros(nNew,1);
        for k = 1:nNew
            [newS(k), gen] = demoSample(gen, scen);
        end
    else
        newS = zeros(0,1);  nRead = 0;
        while ~isempty(s) && s.NumBytesAvailable > 0 && nRead < 200
            nRead = nRead + 1;
            try
                tok = split(readline(s), ",");
                v = str2double(tok(1));
                if numel(tok) >= 3 && str2double(tok(3)) == -1, leadsOff = true; end
                if ~isnan(v), newS(end+1,1) = v; end %#ok<AGROW>
            catch
            end
        end
    end


    % ---- per-sample processing: buffer + R-peak detection ----
    for k = 1:numel(newS)
        x = newS(k);
        sampleCount = sampleCount + 1;
        ecgBuf = [ecgBuf(2:end); x];
        [isPk, pkVal, det] = detectR(x, det, sampleCount, fs);
        if isPk
            pkIdx = sampleCount - 1;
            if ~isempty(peakAbs)
                rrNew = (pkIdx - peakAbs(end)) / fs * 1000;
                if rrNew > 250 && rrNew < 2000
                    rr(end+1)      = rrNew;        %#ok<AGROW>
                    bpmWin(end+1)  = 60000/rrNew;  %#ok<AGROW>
                    beatBpm(end+1) = 60000/rrNew;  %#ok<AGROW>
                end
            end
            peakAbs(end+1) = pkIdx;  peakVal(end+1) = pkVal;  %#ok<AGROW>
            newBeat = true;  tLastBeat = t;
        end
    end
    if numel(rr) > 600,        rr = rr(end-599:end); end
    if numel(bpmWin) > seqLen, bpmWin = bpmWin(end-seqLen+1:end); end
    if ~isempty(bpmWin), bpmShown = mean(bpmWin(max(1,end-3):end)); end


    if ~isempty(newS)
        sessEcg = [sessEcg; newS];                                  %#ok<AGROW>
        sessBpm = [sessBpm; repmat(bpmShown, numel(newS), 1)];      %#ok<AGROW>
    end


    % ---- AI classification (once per beat) ----
    ready = numel(bpmWin) >= seqLen;
    if ready && newBeat
        [lbl, sc] = classify(net, {bpmWin / inputScale});
        cachedLabel = string(lbl);  probs = sc(:);
    elseif ~ready
        cachedLabel = "Calibrating";
    end
    [dispName, stCol, tint, bannerCol, isAlert] = labelStyle(cachedLabel); %#ok<ASGLU>


    % ---- HRV metrics + risk index ----
    sdnn = 0; rmssd = 0; pnn50 = 0; cv = 0;
    if numel(rr) >= 3
        rrw = rr(max(1,end-59):end);
        sdnn = std(rrw);  rmssd = sqrt(mean(diff(rrw).^2));
        pnn50 = 100*mean(abs(diff(rrw)) > 50);  cv = std(rrw)/mean(rrw);
    end
    abnormal = ~(cachedLabel == "Normal" || cachedLabel == "Calibrating");
    cri = min(1, 0.4*min(1,abs(bpmShown-75)/60) + 0.45*min(1,cv/0.25) + 0.15*abnormal);
    riskLevel = 'Low Risk (Class I)';
    if cri > 0.35, riskLevel = 'Moderate Risk (Class II)'; end
    if cri > 0.65, riskLevel = 'High Risk (Critical)'; end


    % ---- banner ----
    if leadsOff
        bannerStr = "WARNING: ELECTRODE LEADS DISCONNECTED";  bannerCol = [0.85 0.45 0];
    elseif cachedLabel == "Calibrating"
        bannerStr = string(sprintf("CALIBRATING AI: collecting beats (%d/%d)", numel(bpmWin), seqLen));
    elseif isAlert
        bannerStr = string(sprintf("ALERT: %s DETECTED", upper(dispName)));
    else
        bannerStr = "SYSTEM STATUS: NOMINAL SINUS RHYTHM (AI MONITOR ACTIVE)";
    end
    if bannerStr ~= lastBanner
        set(hBanner,'String',char(bannerStr),'BackgroundColor',bannerCol);  lastBanner = bannerStr;
    end


    % ---- heart: tint on state change, beat from last R-peak ----
    if cachedLabel ~= lastLabel
        set(hHeart,'FaceVertexCData',min(C0.*tint,1));  lastLabel = cachedLabel;
    end
    tau = t - tLastBeat;  c = 0;
    if tau >= 0 && tau < 0.32, c = sin(pi*tau/0.32)^1.3; end
    set(hgt,'Matrix', makehgtform('zrotate',0.05*c) * makehgtform('scale',[1-0.05*c 1-0.05*c 1-0.04*c]));
    view(axHeart,[18*sin(0.35*t) 12]);


    % ---- plots ----
    set(pECG,'YData',ecgBuf);
    if ~isempty(peakAbs)
        keep = (sampleCount - peakAbs) < maxPoints;
        peakAbs = peakAbs(keep);  peakVal = peakVal(keep);
    end
    set(pPeaks,'XData',(peakAbs - sampleCount)/fs,'YData',peakVal);


    set(hBars,'YData',probs(:)');


    if mod(frame,6) == 0 && sampleCount >= 512
        xw = ecgBuf(end-511:end);  xw = xw - mean(xw);
        w  = 0.54 - 0.46*cos(2*pi*(0:511)'/511);
        Yf = abs(fft(xw .* w)) / sum(w);
        P1 = Yf(1:257);  P1(2:end-1) = 2*P1(2:end-1);
        set(pFFT,'XData',fs*(0:256)'/512,'YData',P1);
        ylim(axFFT,[0 max(0.02, 1.15*max(P1(2:end)))]);
    end


    if newBeat && numel(rr) > 2
        r = rr(max(1,end-199):end);
        set(pHRV,'XData',r(1:end-1),'YData',r(2:end));
        lo = min(r) - 40;  hi = max(r) + 40;
        set(pId,'XData',[lo hi],'YData',[lo hi]);  xlim(axHRV,[lo hi]);  ylim(axHRV,[lo hi]);
    end


    if mod(frame,4) == 0
        if isempty(beatBpm), bAvg = 0; bMax = 0; bMin = 0;
        else, bAvg = mean(beatBpm); bMax = max(beatBpm); bMin = min(beatBpm); end
        msg = sprintf(['HEART RATE\n  Now %6.1f BPM   Avg %6.1f\n  Max %6.1f       Min %6.1f\n\n' ...
                       'HRV (last 60 beats)\n  SDNN  %7.1f ms\n  RMSSD %7.1f ms\n  pNN50 %7.1f %%\n\n' ...
                       'RISK INDEX (CRI)\n  %.2f  [%s]\n\nAI: %s'], ...
                       bpmShown, bAvg, bMax, bMin, sdnn, rmssd, pnn50, cri, riskLevel, dispName);
        set(hStats,'String',cellstr(splitlines(string(msg))));
    end


    if mod(frame,20) == 0 && ishandle(fig)
        setappdata(fig,'sess',struct('ecg',sessEcg,'bpm',sessBpm,'label',cachedLabel,'fs',fs,'rr',rr));
    end
    drawnow limitrate;
end


if ~isempty(s), clear s; end


%% ---------------- 5. AUTO PDF ON CLOSE ----------------
if ~isempty(sessEcg)
    disp("Session ended. Preparing clinical PDF report...");
    if isempty(beatBpm), beatBpm = NaN; end


    % Compute final HRV metrics for report
    sdnn_f = 0; rmssd_f = 0; pnn50_f = 0; cv_f = 0;
    if numel(rr) >= 3
        sdnn_f  = std(rr);
        rmssd_f = sqrt(mean(diff(rr).^2));
        pnn50_f = 100*mean(abs(diff(rr)) > 50);
        cv_f    = std(rr)/mean(rr);
    end
    abnormal_f = ~(cachedLabel == "Normal" || cachedLabel == "Calibrating");
    cri_f = min(1, 0.4*min(1,abs(mean(beatBpm,'omitnan')-75)/60) + 0.45*min(1,cv_f/0.25) + 0.15*abnormal_f);
    riskLevel_f = 'Low Risk (Class I)';
    if cri_f > 0.35, riskLevel_f = 'Moderate Risk (Class II)'; end
    if cri_f > 0.65, riskLevel_f = 'High Risk (Critical)'; end


    % Launch patient info dialog then generate PDF
    exportSession_auto(sessEcg, sessBpm, beatBpm, rr, sdnn_f, rmssd_f, pnn50_f, cri_f, riskLevel_f, cachedLabel, fs);
end


%% ---------------- HELPER FUNCTIONS ----------------
function styleAx(ax, ttl)
    set(ax,'Color',[0.09 0.11 0.15],'XColor',[0.8 0.85 0.9],'YColor',[0.8 0.85 0.9], ...
        'GridColor',[0.5 0.55 0.6],'GridAlpha',0.25,'Box','on','FontSize',9);
    grid(ax,'on');
    title(ax,ttl,'Color','w','FontSize',11,'FontWeight','bold');
end


function n = niceName(c)
    switch c
        case 'Normal',     n = 'Normal';
        case 'Brady',      n = 'Bradycardia';
        case 'Tachy',      n = 'Tachycardia';
        case 'Arrhythmia', n = 'Arrhythmia';
        otherwise,         n = c;
    end
end


function [name, col, tint, bannerCol, isAlert, barCol] = labelStyle(lbl)
    switch char(lbl)
        case 'Normal'
            name = "Normal Sinus Rhythm"; col = [0 1 0.5];   tint = [1 1 1];        bannerCol = [0 0.45 0.2];  isAlert = false; barCol = [0 0.8 0.45];
        case 'Brady'
            name = "Bradycardia";         col = [0 0.8 1];   tint = [0.75 0.85 1.2]; bannerCol = [0.85 0.5 0];  isAlert = true;  barCol = [0 0.7 1];
        case 'Tachy'
            name = "Tachycardia";         col = [1 0.8 0];   tint = [1.15 1.0 0.6];  bannerCol = [0.85 0.5 0];  isAlert = true;  barCol = [1 0.75 0];
        case 'Arrhythmia'
            name = "Arrhythmia";          col = [1 0.2 0.2]; tint = [1.2 0.7 0.7];   bannerCol = [0.75 0.1 0.1]; isAlert = true;  barCol = [1 0.25 0.25];
        otherwise
            name = "Calibrating";         col = [0.6 0.7 0.9]; tint = [1 1 1];       bannerCol = [0.15 0.3 0.55]; isAlert = false; barCol = [0.5 0.6 0.8];
    end
end


function [isPk, pkVal, st] = detectR(x, st, n, fs)
    if n == 1, st.base = x; end
    st.base = st.base + (x - st.base)/fs;
    a = x - st.base;
    st.amp = max(a, st.amp*(1 - 0.4/fs));
    thr = max(0.5*st.amp, 0.2);            
    isPk = false;  pkVal = NaN;
    if st.a1 > thr && st.a1 >= st.a2 && st.a1 > a && (n-1 - st.lastPk) > 0.25*fs
        isPk = true;  pkVal = st.r1;  st.lastPk = n-1;
    end
    st.a2 = st.a1;  st.a1 = a;  st.r1 = x;
end


function [v, g] = demoSample(g, scen)
    fs = 250;
    if g.tb >= g.rrCur                      
        g.tb = g.tb - g.rrCur;  g.pvc = false;
        switch scen
            case 1, base = 75;  jit = 0.03;
            case 2, base = 45;  jit = 0.03;
            case 3, base = 125; jit = 0.03;
            otherwise, base = 100; jit = 0.38;
        end
        g.rrCur = (60/base) * (1 + jit*(2*rand - 1));
        if scen == 4 && rand < 0.18, g.pvc = true; g.rrCur = g.rrCur*0.6; end
        g.rrCur = max(g.rrCur, 0.3);
    end
    tt = g.tb;
    if g.pvc
        v = 1.0 + 1.3*gauss(tt,0.14,0.035) - 0.45*gauss(tt,0.36,0.07);
    else
        % Restored missing minus sign on 0.25 below
        v = 1.0 - 0.12*gauss(tt,0.115,0.008) + 1.0*gauss(tt,0.13,0.010) ...
- 0.25*gauss(tt,0.145,0.009) + 0.3*gauss(tt,0.30,0.045); 


        if scen ~= 4, v = v + 0.12*gauss(tt,0.06,0.025); end     
    end
    v = v + 0.015*randn;
    if scen == 4, v = v + 0.05*randn; end
    g.tb = g.tb + 1/fs;
end
function y = gauss(t,c,w), y = exp(-((t-c)/w)^2); end


function [F, V, C] = createHeartMesh()
    if exist('heart.stl','file')
        TR = stlread('heart.stl');
        F = TR.ConnectivityList;  V = TR.Points;
        V = V - (min(V,[],1)+max(V,[],1))/2;
        V = V ./ max(abs(V(:))) * 3;               
        C = repmat([0.65 0.12 0.14], size(V,1), 1);
        return
    end
    xs = linspace(-2.4,2.3,70);  ys = linspace(-2.7,4.2,88);  zs = linspace(-2.0,1.6,56);
    [X,Y,Z] = meshgrid(xs,ys,zs);       
    k = 0.10;
    tp = 1 - 0.45*min(1,max(0,(-0.5 - Y)/1.85)).^1.2;          
    d = (sqrt(((X-0.15)./(1.5*tp)).^2 + ((Y+0.5)/1.85).^2 + (Z./(1.2*tp)).^2) - 1) * 1.1;   
    d = smin(d, ellSdf(X,Y,Z,[-0.95 -0.55 0.45],[0.9 1.25 0.85]), k);    
    d = smin(d, ellSdf(X,Y,Z,[-1.45 0.95 0],[0.8 1.05 0.75]), k);        
    d = smin(d, ellSdf(X,Y,Z,[0.35 1.2 -0.95],[1.15 0.65 0.65]), k);     
    d = smin(d, ellSdf(X,Y,Z,[-0.95 1.5 0.7],[0.55 0.5 0.28]), k);       
    d = smin(d, ellSdf(X,Y,Z,[1.0 1.25 0.6],[0.5 0.45 0.25]), k);        
    d = smin(d, ellSdf(X,Y,Z,[-0.3 0.85 0.8],[0.5 0.5 0.4]), k);         
    ves = { ...
        [0 1.0 0.1; 0 1.6 0.05; 0 2.3 -0.05; 0.4 2.9 -0.25; 1.0 3.0 -0.5; 1.5 2.6 -0.7; 1.6 1.8 -0.8; 1.6 0.9 -0.85], 0.31;   
        [0.15 2.9 -0.2; 0.05 3.4 -0.2; 0 3.9 -0.2], 0.16;
        [0.6 3.0 -0.3; 0.55 3.5 -0.3; 0.5 4.0 -0.3], 0.12;
        [1.0 2.98 -0.5; 1.2 3.4 -0.5; 1.35 3.85 -0.5], 0.13;
        [-0.25 1.0 0.8; -0.3 1.6 0.75; -0.2 2.05 0.4; 0 2.4 0], 0.33;                                                      
        [0 2.4 0; 0.6 2.4 -0.4; 1.3 2.15 -0.75; 1.8 1.9 -1.0], 0.23;
        [0 2.4 0; -0.5 2.4 -0.4; -1.1 2.35 -0.65; -1.7 2.25 -0.85], 0.23;
        [-1.3 1.4 0.1; -1.32 2.2 0; -1.3 3.2 -0.05], 0.26;                                                                 
        [-1.25 0.2 -0.3; -1.25 -0.5 -0.45; -1.2 -1.1 -0.5], 0.28;                                                         
        [0.9 1.0 -1.1; 1.5 1.2 -1.35], 0.17;
        [1.0 0.7 -1.15; 1.7 0.7 -1.4], 0.17;
        [-0.3 1.1 -1.3; -0.9 1.3 -1.6], 0.17;
        [-0.3 0.75 -1.3; -0.95 0.75 -1.65], 0.17};
    for j = 1:size(ves,1)
        Mv = ves{j,1};  r0 = ves{j,2};  m = size(Mv,1);
        P = interp1(1:m, Mv, linspace(1,m,12), 'pchip');
        dv = inf(size(X));
        for i = 1:size(P,1)-1
            dv = min(dv, segDist(X,Y,Z,P(i,:),P(i+1,:)) - r0*(1 - 0.12*i/(size(P,1)-1)));
        end
        d = smin(d, dv, 0.07);
    end
    [F, Va] = isosurface(X,Y,Z,d,0);


    x = Va(:,1);  y = Va(:,2);  z = Va(:,3);
    sstep = @(a,b,v) (min(1,max(0,(v-a)/(b-a)))).^2 .* (3 - 2*min(1,max(0,(v-a)/(b-a))));
    wV = sstep(1.7,2.1,y);  wA = (1-wV) .* sstep(0.6,1.0,y);
    C = [0.60 0.09 0.11].*(1-wA-wV) + [0.62 0.20 0.24].*wA + [0.82 0.52 0.46].*wV;
    ivc = (x < -1.0) & (z < -0.35) & (y < 0.3);
    C(ivc,:) = repmat([0.55 0.35 0.5], nnz(ivc), 1);
    mott = 0.5 + 0.5*sin(4*x+1).*sin(5*y).*sin(4*z+2);
    C = min(1, C .* (0.92 + 0.16*mott));


    V = [Va(:,1), -Va(:,3), Va(:,2)];
    V = V - (min(V,[],1)+max(V,[],1))/2;
    th = 0.38;
    Xn = V(:,1)*cos(th) - V(:,3)*sin(th);
    Zn = V(:,1)*sin(th) + V(:,3)*cos(th);
    V(:,1) = Xn;  V(:,3) = Zn;
end


function d = ellSdf(X,Y,Z,c,r)
    d = (sqrt(((X-c(1))/r(1)).^2 + ((Y-c(2))/r(2)).^2 + ((Z-c(3))/r(3)).^2) - 1) * min(r);
end
function r = smin(a,b,k)
    r = -k*log(exp(-a/k) + exp(-b/k));
end
function d = segDist(X,Y,Z,a,b)
    ab = b - a;
    t = ((X-a(1))*ab(1) + (Y-a(2))*ab(2) + (Z-a(3))*ab(3)) / (ab*ab');
    t = min(max(t,0),1);
    d = sqrt((X-a(1)-t*ab(1)).^2 + (Y-a(2)-t*ab(2)).^2 + (Z-a(3)-t*ab(3)).^2);
end


% =========================================================================
% exportSession  – called by the button in the live dashboard
% =========================================================================
function exportSession(fig)
    S = getappdata(fig,'sess');
    if isempty(S.ecg), msgbox('No data recorded yet. Please wait.','Export'); return; end


    % ---- save .mat and .csv as before ----
    stamp = char(datetime('now','Format','yyyy-MM-dd_HH-mm-ss'));
    matName = ['clinical_session_' stamp '.mat'];
    csvName = ['clinical_session_' stamp '.csv'];
    sessionEcgHistory = S.ecg;  sessionBpmHistory = S.bpm;  cachedPredClass = S.label; %#ok<NASGU>
    fsv = S.fs;  rrIntervals = S.rr;                                                    %#ok<NASGU>
    save(matName,'sessionEcgHistory','sessionBpmHistory','cachedPredClass','fsv','rrIntervals');
    tt = (0:numel(S.ecg)-1)'/S.fs;
    writetable(table(tt,S.ecg(:),S.bpm(:),'VariableNames',{'time_s','ecg_mV','bpm'}),csvName);


    % ---- compute metrics ----
    bpmVec = S.bpm(S.bpm > 0);
    rrv = S.rr;
    sdnn_v = 0; rmssd_v = 0; pnn50_v = 0; cv_v = 0;
    if numel(rrv) >= 3
        sdnn_v  = std(rrv);
        rmssd_v = sqrt(mean(diff(rrv).^2));
        pnn50_v = 100*mean(abs(diff(rrv)) > 50);
        cv_v    = std(rrv)/mean(rrv);
    end
    abnormal_v = ~(S.label == "Normal" || S.label == "Calibrating");
    bpmMean = mean(bpmVec,'omitnan');
    cri_v = min(1, 0.4*min(1,abs(bpmMean-75)/60) + 0.45*min(1,cv_v/0.25) + 0.15*abnormal_v);
    riskLevel_v = 'Low Risk (Class I)';
    if cri_v > 0.35, riskLevel_v = 'Moderate Risk (Class II)'; end
    if cri_v > 0.65, riskLevel_v = 'High Risk (Critical)'; end


    % ---- patient info dialog ----
    patient = collectPatientInfo();
    if isempty(patient)
        msgbox(sprintf('Data saved:\n%s\n%s\n(PDF generation cancelled)',matName,csvName),'Export');
        return;
    end


    % ---- build beat-to-beat BPM array from sessEcg for graphs ----
    beatBpmEst = bpmVec;


    % ---- generate clinical PDF ----
    pdfName = generateClinicalPDF(S.ecg, S.bpm, beatBpmEst, rrv, ...
        sdnn_v, rmssd_v, pnn50_v, cri_v, riskLevel_v, S.label, S.fs, patient, stamp);


    msgbox(sprintf('Export complete:\n%s\n%s\n%s',matName,csvName,pdfName),'Export');
end


% =========================================================================
% exportSession_auto – called automatically when figure closes
% =========================================================================
function exportSession_auto(sessEcg, sessBpm, beatBpm, rr, sdnn, rmssd, pnn50, cri, riskLevel, cachedLabel, fs)
    patient = collectPatientInfo();
    if isempty(patient)
        disp("PDF generation cancelled by user.");
        return;
    end
    stamp = char(datetime('now','Format','yyyy-MM-dd_HH-mm-ss'));
    pdfName = generateClinicalPDF(sessEcg, sessBpm, beatBpm, rr, ...
        sdnn, rmssd, pnn50, cri, riskLevel, cachedLabel, fs, patient, stamp);
    disp(['Clinical PDF saved: ' pdfName]);
end


% =========================================================================
% collectPatientInfo  –  input dialog, returns struct or [] if cancelled
% =========================================================================
function patient = collectPatientInfo()
    todayStr = char(datetime('now','Format','dd/MM/yyyy'));
    prompts  = {'Patient Full Name:','Age (years):','Gender (M/F/Other):', ...
                'Date of Study (dd/mm/yyyy):','Referring Physician:', ...
                'Clinical Notes / Chief Complaint (optional):'};
    defaults = {'',  '',  'M',  todayStr,  'Dr. —',  'Routine ECG screening.'};
    answer   = inputdlg(prompts, 'Patient Information — ECG_HACKZEE', [1 60], defaults);
    if isempty(answer)
        patient = [];
        return;
    end
    patient.name       = strtrim(answer{1});
    patient.age        = strtrim(answer{2});
    patient.gender     = strtrim(answer{3});
    patient.date       = strtrim(answer{4});
    patient.physician  = strtrim(answer{5});
    patient.notes      = strtrim(answer{6});
    if isempty(patient.name), patient.name = 'Anonymous'; end
end


% =========================================================================
% generateClinicalPDF
% =========================================================================
function pdfName = generateClinicalPDF(sessEcg, sessBpm, beatBpm, rr, ...
        sdnn, rmssd, pnn50, cri, riskLevel, cachedLabel, fs, patient, stamp)


    % ---- derive vitals ----
    bpmVec  = sessBpm(sessBpm > 0);
    if isempty(bpmVec), bpmVec = NaN; end
    bpmNow  = bpmVec(end);
    bpmAvg  = mean(bpmVec,'omitnan');
    bpmMax  = max(bpmVec);
    bpmMin  = min(bpmVec);
    durSec  = numel(sessEcg) / fs;
    reportID = ['RPT-' stamp(1:10) '-' num2str(round(rand()*9000+1000))];
    cv_v    = 0;
    if numel(rr) >= 2, cv_v = std(rr)/mean(rr)*100; end


    % ---- colours ----
    DARK_BLUE  = [0.08 0.18 0.38];
    MED_BLUE   = [0.18 0.36 0.66];
    LIGHT_BLUE = [0.88 0.93 0.99];
    GREEN      = [0.04 0.55 0.22];
    ORANGE     = [0.82 0.44 0.00];
    RED        = [0.75 0.08 0.08];
    GREY_LT    = [0.95 0.95 0.96];


    if bpmNow >= 60 && bpmNow <= 100
        bpmCol = GREEN;
    elseif bpmNow > 100 || bpmNow < 50
        bpmCol = RED;
    else
        bpmCol = ORANGE;
    end


    switch char(cachedLabel)
        case 'Normal',     diagName = 'Normal Sinus Rhythm';     diagCol = GREEN;
        case 'Brady',      diagName = 'Bradycardia';              diagCol = ORANGE;
        case 'Tachy',      diagName = 'Tachycardia';              diagCol = ORANGE;
        case 'Arrhythmia', diagName = 'Arrhythmia';               diagCol = RED;
        otherwise,         diagName = 'Undetermined';             diagCol = MED_BLUE;
    end


    switch char(cachedLabel)
        case 'Normal'
            condTxt = sprintf(['FINDINGS: No significant arrhythmia detected.\n' ...
                'Normal sinus rhythm within physiological limits.\n\n' ...
                'RECOMMENDATION: Routine follow-up. No immediate intervention required.']);
        case 'Brady'
            condTxt = sprintf(['FINDINGS: Heart rate below 60 BPM — Bradycardia confirmed.\n' ...
                'Possible etiologies: Athletic adaptation, hypothyroidism, medication effect\n' ...
                '  (beta-blockers, digoxin), sick sinus syndrome, vasovagal episode.\n\n' ...
                'RECOMMENDATION: Holter monitor if symptomatic (dizziness, syncope).\n' ...
                'Thyroid panel; review current medications; electrolyte screen.']);
        case 'Tachy'
            condTxt = sprintf(['FINDINGS: Heart rate above 100 BPM — Tachycardia confirmed.\n' ...
                'Possible etiologies: Anxiety/stress, dehydration, fever, anaemia, SVT,\n' ...
                '  atrial flutter, inappropriate sinus tachycardia, thyrotoxicosis.\n\n' ...
                'RECOMMENDATION: 12-lead ECG; thyroid panel; FBC and metabolic screen.\n' ...
                'Electrophysiology referral if recurrent or symptomatic SVT.']);
        case 'Arrhythmia'
            condTxt = sprintf(['FINDINGS: Irregular rhythm with variable RR intervals detected.\n' ...
                'Possible etiologies: Atrial Fibrillation (AF), Premature Atrial/Ventricular\n' ...
                '  Contractions (PACs/PVCs), 2nd-degree AV block, Wolf-Parkinson-White.\n\n' ...
                'RECOMMENDATION: URGENT cardiology referral. CHA2DS2-VASc score;\n' ...
                'anticoagulation assessment; 24-hour Holter; echocardiogram.']);
        otherwise
            condTxt = 'Insufficient data for clinical conclusion. Repeat study recommended.';
    end


    if cri < 0.35,     riskCol = GREEN;
    elseif cri < 0.65, riskCol = ORANGE;
    else,              riskCol = RED;
    end


    % =========================================================
    %  PAGE 1 
    % =========================================================
    fig1 = figure('Visible','off','Units','points','Position',[50 50 850 1100],'Color','w');


    annotation(fig1,'rectangle',[0 0.935 1 0.065],'FaceColor',DARK_BLUE,'EdgeColor','none');
    annotation(fig1,'textbox',[0.01 0.935 0.75 0.065], ...
        'String','ECG\_HACKZEE  Clinical Intelligence System', ...
        'Color','w','FontSize',18,'FontWeight','bold','EdgeColor','none', ...
        'VerticalAlignment','middle','FitBoxToText','off');
    annotation(fig1,'textbox',[0.76 0.935 0.23 0.065], ...
        'String',sprintf('Cardiology Screening\nAI-Assisted ECG Report'), ...
        'Color',[0.7 0.85 1],'FontSize',9,'EdgeColor','none', ...
        'VerticalAlignment','middle','HorizontalAlignment','right');
    annotation(fig1,'rectangle',[0 0.928 1 0.007],'FaceColor',MED_BLUE,'EdgeColor','none');


    annotation(fig1,'rectangle',[0.03 0.82 0.94 0.102],'FaceColor',LIGHT_BLUE,'EdgeColor',MED_BLUE,'LineWidth',1.2);
    annotation(fig1,'textbox',[0.04 0.895 0.92 0.025], ...
        'String','PATIENT INFORMATION', ...
        'Color',DARK_BLUE,'FontSize',9,'FontWeight','bold','EdgeColor','none');


    leftInfo = sprintf(['Name:             %s\n' ...
                        'Age:              %s years\n' ...
                        'Gender:           %s'], ...
        patient.name, patient.age, patient.gender);
    annotation(fig1,'textbox',[0.04 0.820 0.44 0.075], ...
        'String',leftInfo,'Color',[0.1 0.1 0.2],'FontSize',10, ...
        'FontName','FixedWidth','EdgeColor','none','VerticalAlignment','top');


    rightInfo = sprintf(['Date of Study:    %s\n' ...
                         'Referring Phys.:  %s\n' ...
                         'Report ID:        %s'], ...
        patient.date, patient.physician, reportID);
    annotation(fig1,'textbox',[0.50 0.820 0.46 0.075], ...
        'String',rightInfo,'Color',[0.1 0.1 0.2],'FontSize',10, ...
        'FontName','FixedWidth','EdgeColor','none','VerticalAlignment','top');


    annotation(fig1,'textbox',[0.03 0.790 0.50 0.022], ...
        'String','CARDIAC VITALS','Color',DARK_BLUE,'FontSize',9, ...
        'FontWeight','bold','EdgeColor','none');


    vitPos = [0.03 0.680; 0.28 0.680; 0.53 0.680; 0.72 0.680];
    vitLbl = {'CURRENT BPM','AVERAGE BPM','MAX BPM','MIN BPM'};
    vitVal = [bpmNow, bpmAvg, bpmMax, bpmMin];
    vitWid = [0.22 0.22 0.17 0.17];
    for vi = 1:4
        x0 = vitPos(vi,1);  y0 = vitPos(vi,2);  ww = vitWid(vi);
        vc = GREY_LT;
        if vi == 1, vc = bpmCol + 0.65*(1-bpmCol); end 
        annotation(fig1,'rectangle',[x0 y0 ww 0.105],'FaceColor',vc,'EdgeColor',MED_BLUE,'LineWidth',0.8);
        annotation(fig1,'textbox',[x0+0.01 y0+0.065 ww-0.02 0.035], ...
            'String',vitLbl{vi},'Color',DARK_BLUE,'FontSize',7.5,'FontWeight','bold','EdgeColor','none', ...
            'HorizontalAlignment','center');
        if vi == 1, vc2 = bpmCol; else, vc2 = DARK_BLUE; end
        annotation(fig1,'textbox',[x0+0.01 y0+0.015 ww-0.02 0.050], ...
            'String',sprintf('%.0f',vitVal(vi)),'Color',vc2,'FontSize',22,'FontWeight','bold', ...
            'EdgeColor','none','HorizontalAlignment','center');
    end


    annotation(fig1,'textbox',[0.03 0.655 0.50 0.022], ...
        'String',sprintf('Session duration: %.1f s   |   Total beats: %d   |   Sample rate: %d Hz', ...
                         durSec, numel(rr)+1, fs), ...
        'Color',[0.4 0.4 0.5],'FontSize',8,'EdgeColor','none');


    annotation(fig1,'rectangle',[0.56 0.680 0.41 0.130],'FaceColor',GREY_LT,'EdgeColor',MED_BLUE,'LineWidth',1.2);
    annotation(fig1,'textbox',[0.57 0.775 0.39 0.025], ...
        'String','AI DIAGNOSIS  (LSTM Classifier)', ...
        'Color',DARK_BLUE,'FontSize',9,'FontWeight','bold','EdgeColor','none');
    annotation(fig1,'textbox',[0.57 0.720 0.39 0.055], ...
        'String',diagName,'Color',diagCol,'FontSize',17,'FontWeight','bold','EdgeColor','none', ...
        'VerticalAlignment','middle');
    annotation(fig1,'textbox',[0.57 0.683 0.39 0.035], ...
        'String',sprintf('Risk Index (CRI): %.2f  |  %s', cri, riskLevel), ...
        'Color',riskCol,'FontSize',9,'FontWeight','bold','EdgeColor','none');


    annotation(fig1,'textbox',[0.03 0.630 0.94 0.020], ...
        'String','HEART RATE VARIABILITY (HRV) ANALYSIS', ...
        'Color',DARK_BLUE,'FontSize',9,'FontWeight','bold','EdgeColor','none');


    annotation(fig1,'rectangle',[0.03 0.590 0.94 0.040],'FaceColor',DARK_BLUE,'EdgeColor','none');
    hdrCols = {'METRIC','VALUE','NORMAL RANGE','INTERPRETATION'};
    hdrX    = [0.04 0.24 0.44 0.64];
    hdrW    = [0.19 0.18 0.18 0.33];
    for hi = 1:4
        annotation(fig1,'textbox',[hdrX(hi) 0.592 hdrW(hi) 0.035], ...
            'String',hdrCols{hi},'Color','w','FontSize',9,'FontWeight','bold', ...
            'EdgeColor','none','VerticalAlignment','middle');
    end


    rrMean = NaN;
    if numel(rr) >= 1, rrMean = mean(rr); end
    hrvRows = {
        'SDNN (ms)',       sprintf('%.1f',sdnn),   '> 50 ms (normal)',   interpretHRV('sdnn',sdnn);
        'RMSSD (ms)',      sprintf('%.1f',rmssd),  '> 42 ms (normal)',   interpretHRV('rmssd',rmssd);
        'pNN50 (%)',       sprintf('%.1f',pnn50),  '> 3 % (normal)',     interpretHRV('pnn50',pnn50);
        'Mean RR (ms)',    sprintf('%.0f',rrMean), '600-1000 ms',        interpretHRV('rr',rrMean);
        'CV RR (%)',       sprintf('%.1f',cv_v),   '< 10 % (normal)',    interpretHRV('cv',cv_v);
    };
    rowColors = {GREY_LT; 'w'; GREY_LT; 'w'; GREY_LT};
    rowY = [0.550 0.510 0.470 0.430 0.390];
    for ri = 1:size(hrvRows,1)
        annotation(fig1,'rectangle',[0.03 rowY(ri) 0.94 0.040], ...
            'FaceColor',rowColors{ri},'EdgeColor',[0.8 0.82 0.85],'LineWidth',0.5);
        for ci = 1:4
            annotation(fig1,'textbox',[hdrX(ci) rowY(ri)+0.003 hdrW(ci) 0.035], ...
                'String',hrvRows{ri,ci},'Color',[0.1 0.1 0.2],'FontSize',9, ...
                'EdgeColor','none','VerticalAlignment','middle');
        end
    end


    annotation(fig1,'rectangle',[0.03 0.22 0.94 0.165],'FaceColor',GREY_LT,'EdgeColor',MED_BLUE,'LineWidth',1.2);
    annotation(fig1,'textbox',[0.04 0.358 0.92 0.022], ...
        'String','CLINICAL INTERPRETATION & RECOMMENDATIONS', ...
        'Color',DARK_BLUE,'FontSize',9,'FontWeight','bold','EdgeColor','none');
    annotation(fig1,'textbox',[0.04 0.224 0.92 0.132], ...
        'String',condTxt,'Color',[0.1 0.12 0.2],'FontSize',9.5, ...
        'EdgeColor','none','VerticalAlignment','top');


    if ~isempty(patient.notes)
        annotation(fig1,'textbox',[0.03 0.175 0.94 0.040], ...
            'String',['Clinical Notes: ' patient.notes], ...
            'Color',[0.35 0.35 0.45],'FontSize',8.5,'EdgeColor','none','VerticalAlignment','top');
    end


    annotation(fig1,'rectangle',[0.03 0.085 0.94 0.080],'FaceColor',[1 0.98 0.90],'EdgeColor',[0.85 0.65 0],'LineWidth',1);
    annotation(fig1,'textbox',[0.04 0.088 0.92 0.074], ...
        'String',sprintf(['⚠  IMPORTANT DISCLAIMER\n' ...
            'This report was generated by the ECG\\_HACKZEE AI screening system and is NOT a substitute for professional medical diagnosis.\n' ...
            'All findings must be reviewed and interpreted by a qualified physician before clinical decisions are made.\n' ...
            'AI classification accuracy is limited by training data quality and sensor noise.']), ...
        'Color',[0.55 0.38 0.00],'FontSize',8,'EdgeColor','none','VerticalAlignment','top');


    annotation(fig1,'rectangle',[0 0 1 0.080],'FaceColor',[0.12 0.14 0.18],'EdgeColor','none');
    annotation(fig1,'textbox',[0.02 0.010 0.96 0.060], ...
        'String',sprintf(['Generated by ECG\\_HACKZEE Clinical Intelligence System  |  %s\n' ...
                          'For screening purposes only — NOT a medical diagnosis  |  %s'], ...
                          char(datetime('now','Format','dd MMM yyyy HH:mm')), reportID), ...
        'Color',[0.65 0.72 0.82],'FontSize',8,'EdgeColor','none','VerticalAlignment','middle', ...
        'HorizontalAlignment','center');


    % =========================================================
    %  PAGE 2 
    % =========================================================
    fig2 = figure('Visible','off','Units','points','Position',[50 50 850 1100],'Color','w');


    annotation(fig2,'rectangle',[0 0.935 1 0.065],'FaceColor',DARK_BLUE,'EdgeColor','none');
    annotation(fig2,'textbox',[0.01 0.935 0.75 0.065], ...
        'String','ECG\_HACKZEE  —  Graphical Data Report', ...
        'Color','w','FontSize',18,'FontWeight','bold','EdgeColor','none', ...
        'VerticalAlignment','middle','FitBoxToText','off');
    annotation(fig2,'textbox',[0.76 0.935 0.23 0.065], ...
        'String',sprintf('%s  |  Age %s\nPage 2 of 2', patient.name, patient.age), ...
        'Color',[0.7 0.85 1],'FontSize',9,'EdgeColor','none', ...
        'VerticalAlignment','middle','HorizontalAlignment','right');
    annotation(fig2,'rectangle',[0 0.928 1 0.007],'FaceColor',MED_BLUE,'EdgeColor','none');


    ax1 = axes(fig2,'Position',[0.07 0.700 0.88 0.210]);
    di = 1:max(1,floor(numel(sessEcg)/20000)):numel(sessEcg);
    tPlot = (di-1)/fs;
    plot(ax1,tPlot,sessEcg(di),'Color',[0.15 0.55 0.25],'LineWidth',0.8);
    set(ax1,'Color',GREY_LT,'Box','on','FontSize',8,'GridAlpha',0.3);
    grid(ax1,'on');
    title(ax1,sprintf('Full Session ECG Trace  (%d samples, %.1f s)', numel(sessEcg), durSec), ...
        'FontSize',10,'FontWeight','bold','Color',DARK_BLUE);
    xlabel(ax1,'Time (s)','FontSize',8); ylabel(ax1,'Voltage (mV)','FontSize',8);


    % ---- FIXED RUNTIME CRASH: SAFELY SET YLIM ----
    ax2 = axes(fig2,'Position',[0.07 0.450 0.88 0.200]);
    bpmTrend = sessBpm(sessBpm > 0);
    if ~isempty(bpmTrend)
        tBpm = linspace(0, durSec, numel(bpmTrend));
        fill(ax2,[tBpm fliplr(tBpm)],[bpmTrend' zeros(size(bpmTrend'))], ...
            [0.7 0.88 0.98],'EdgeColor','none','FaceAlpha',0.5); hold(ax2,'on');
        plot(ax2,tBpm,bpmTrend,'Color',MED_BLUE,'LineWidth',1.5);
        yline(ax2,60,'--','Color',GREEN,'LineWidth',1,'Label','60 BPM');
        yline(ax2,100,'--','Color',ORANGE,'LineWidth',1,'Label','100 BPM');
        hold(ax2,'off');
        
        % Prevents crashing when min/max evaluates to empty []
        y_min = max(0, min(bpmTrend) - 10);
        y_max = max(bpmTrend) + 10;
        if y_max > y_min
            ylim(ax2, [y_min, y_max]);
        end
    else
        ylim(ax2, [0, 150]); % Safe fallback
    end
    set(ax2,'Color',GREY_LT,'Box','on','FontSize',8,'GridAlpha',0.3);
    grid(ax2,'on');
    title(ax2,'Beat-to-Beat Heart Rate Trend','FontSize',10,'FontWeight','bold','Color',DARK_BLUE);
    xlabel(ax2,'Time (s)','FontSize',8); ylabel(ax2,'BPM','FontSize',8);


    ax3 = axes(fig2,'Position',[0.07 0.185 0.40 0.210]);
    if numel(rr) > 3
        scatter(ax3,rr(1:end-1),rr(2:end),18,[0.1 0.55 0.45],'filled','MarkerFaceAlpha',0.65);
        hold(ax3,'on');
        lo = min(rr)-30;  hi = max(rr)+30;
        plot(ax3,[lo hi],[lo hi],'--','Color',[0.6 0.6 0.65],'LineWidth',1);
        hold(ax3,'off');
        xlim(ax3,[lo hi]); ylim(ax3,[lo hi]);
    end
    set(ax3,'Color',GREY_LT,'Box','on','FontSize',8,'GridAlpha',0.3);
    grid(ax3,'on');
    title(ax3,'HRV Poincaré Plot','FontSize',10,'FontWeight','bold','Color',DARK_BLUE);
    xlabel(ax3,'RR_n (ms)','FontSize',8); ylabel(ax3,'RR_{n+1} (ms)','FontSize',8);


    ax4 = axes(fig2,'Position',[0.56 0.185 0.39 0.210]);
    if numel(sessEcg) >= 512
        nfft = min(4096, 2^nextpow2(numel(sessEcg)));
        xw   = sessEcg(max(1,end-nfft+1):end);
        xw   = xw - mean(xw);
        w    = 0.54 - 0.46*cos(2*pi*(0:numel(xw)-1)'/(numel(xw)-1));
        Yf   = abs(fft(xw .* w)) / sum(w);
        nhalf = floor(numel(xw)/2)+1;
        P1   = Yf(1:nhalf);  P1(2:end-1) = 2*P1(2:end-1);
        fVec = fs*(0:nhalf-1)'/numel(xw);
        hold(ax4,'on');
        fill(ax4,[0.04 0.04 0.15 0.15],[0 max(P1)*1.1 max(P1)*1.1 0],[0.85 0.88 1],'EdgeColor','none','FaceAlpha',0.5);
        fill(ax4,[0.15 0.15 0.40 0.40],[0 max(P1)*1.1 max(P1)*1.1 0],[0.85 1 0.88],'EdgeColor','none','FaceAlpha',0.5);
        plot(ax4,fVec,P1,'Color',[0.55 0.18 0.72],'LineWidth',1.5);
        text(ax4,0.09,max(P1)*0.7,'LF','FontSize',7,'Color',[0.3 0.3 0.7],'HorizontalAlignment','center');
        text(ax4,0.28,max(P1)*0.7,'HF','FontSize',7,'Color',[0.1 0.5 0.2],'HorizontalAlignment','center');
        hold(ax4,'off');
        xlim(ax4,[0 0.5]);
    end
    set(ax4,'Color',GREY_LT,'Box','on','FontSize',8,'GridAlpha',0.3);
    grid(ax4,'on');
    title(ax4,'Frequency Spectrum (HRV)','FontSize',10,'FontWeight','bold','Color',DARK_BLUE);
    xlabel(ax4,'Frequency (Hz)','FontSize',8); ylabel(ax4,'Magnitude','FontSize',8);


    annotation(fig2,'rectangle',[0 0 1 0.080],'FaceColor',[0.12 0.14 0.18],'EdgeColor','none');
    annotation(fig2,'textbox',[0.02 0.010 0.96 0.060], ...
        'String',sprintf(['Generated by ECG\\_HACKZEE Clinical Intelligence System  |  %s\n' ...
                          'For screening purposes only — NOT a medical diagnosis  |  %s'], ...
                          char(datetime('now','Format','dd MMM yyyy HH:mm')), reportID), ...
        'Color',[0.65 0.72 0.82],'FontSize',8,'EdgeColor','none','VerticalAlignment','middle', ...
        'HorizontalAlignment','center');


    pdfName = ['Clinical_Report_' stamp '.pdf'];
    exportgraphics(fig1, pdfName, 'ContentType','vector','Append',false);
    exportgraphics(fig2, pdfName, 'ContentType','vector','Append',true);
    close(fig1); close(fig2);
end


function s = interpretHRV(metric, val)
    if isnan(val), s = 'Insufficient data'; return; end
    switch metric
        case 'sdnn'
            if val >= 50,     s = 'Normal';
            elseif val >= 20, s = 'Borderline low';
            else,             s = 'Reduced — risk elevated'; end
        case 'rmssd'
            if val >= 42,     s = 'Normal';
            elseif val >= 20, s = 'Borderline';
            else,             s = 'Reduced vagal tone'; end
        case 'pnn50'
            if val >= 3,      s = 'Normal';
            elseif val >= 1,  s = 'Borderline';
            else,             s = 'Low — autonomic stress'; end
        case 'rr'
            if val >= 600 && val <= 1000, s = 'Normal (60-100 BPM range)';
            elseif val > 1000,            s = 'Prolonged (Bradycardia range)';
            else,                         s = 'Short (Tachycardia range)'; end
        case 'cv'
            if val < 10,      s = 'Normal';
            elseif val < 20,  s = 'Mildly elevated';
            else,             s = 'High variability'; end
        otherwise,            s = '';
    end
end