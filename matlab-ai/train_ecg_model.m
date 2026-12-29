% ECG_HACKZEE AI TRAINING v2 - beat-to-beat BPM windows
clear; clc; close all; rng(42);

seqLen = 30; inputScale = 100; nPerClass = 600;
classes = ["Normal","Brady","Tachy","Arrhythmia"];

X = cell(nPerClass*numel(classes),1); Y = strings(numel(X),1); n = 0;
for i = 1:nPerClass
    for c = classes
        n = n + 1;
        X{n} = genBeatBpm(c, seqLen) / inputScale;   % 1 x seqLen
        Y(n) = c;
    end
end
Y = categorical(Y);

p = randperm(numel(X)); nTr = round(0.8*numel(X));
tr = p(1:nTr); va = p(nTr+1:end);

layers = [ ...
    sequenceInputLayer(1,'Name','input')
    lstmLayer(64,'OutputMode','last','Name','lstm')
    dropoutLayer(0.2,'Name','drop')
    fullyConnectedLayer(numel(classes),'Name','fc')
    softmaxLayer('Name','softmax')
    classificationLayer('Name','output')];

options = trainingOptions('adam', ...
    'MaxEpochs',30,'MiniBatchSize',32,'InitialLearnRate',1e-3, ...
    'GradientThreshold',1,'Shuffle','every-epoch', ...
    'ValidationData',{X(va),Y(va)},'ValidationFrequency',30, ...
    'Plots','training-progress','Verbose',false);

net = trainNetwork(X(tr), Y(tr), layers, options);

pred = classify(net, X(va));
fprintf("Validation accuracy: %.1f%% (synthetic data - NOT clinical validation)\n", 100*mean(pred==Y(va)));
figure; confusionchart(Y(va), pred);

save('ecg_lstm_model.mat','net','classes','seqLen','inputScale');
disp("Saved ecg_lstm_model.mat");

function bpm = genBeatBpm(cls, n)
switch cls
    case "Normal",     base = 60 + 35*rand;  jit = 0.01 + 0.04*rand;
    case "Brady",      base = 38 + 20*rand;  jit = 0.01 + 0.05*rand;
    case "Tachy",      base = 105 + 55*rand; jit = 0.01 + 0.04*rand;
    case "Arrhythmia", base = 55 + 85*rand;  jit = 0.25 + 0.20*rand;
end
rrSec = (60/base) * (1 + jit*(2*rand(1,n) - 1));
if cls == "Normal"                                  % respiratory sinus arrhythmia
    rrSec = rrSec .* (1 + 0.03*sin(2*pi*(1:n)*0.25 + 2*pi*rand));
end
if cls == "Arrhythmia"                              % premature beats
    pv = rand(1,n) < 0.15; rrSec(pv) = rrSec(pv)*0.6;
end
bpm = 60 ./ max(rrSec, 0.3);                        % 1 x n row
end