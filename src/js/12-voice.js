// ── VOICE INPUT ──────────────────────────────────────────
let recognition = null;
let isRecording = false;

function toggleVoice() {
  if (!('webkitSpeechRecognition' in window) && !('SpeechRecognition' in window)) {
    alert('Seu navegador não suporta reconhecimento de voz. Use o Edge ou Chrome.');
    return;
  }
  if (isRecording) {
    stopVoice();
  } else {
    startVoice();
  }
}

function startVoice() {
  const SpeechRecognition = window.SpeechRecognition || window.webkitSpeechRecognition;
  recognition = new SpeechRecognition();
  recognition.lang = 'pt-BR';
  recognition.continuous = false;
  recognition.interimResults = true;

  const btn = document.getElementById('voice-btn');
  const input = document.getElementById('ai-input');

  recognition.onstart = () => {
    isRecording = true;
    btn.classList.add('recording');
    btn.textContent = '⏹️';
    btn.title = 'Clique para parar';
    input.placeholder = 'Ouvindo... fale a demanda';
  };

  recognition.onresult = (e) => {
    let transcript = '';
    for (let i = e.resultIndex; i < e.results.length; i++) {
      transcript += e.results[i][0].transcript;
    }
    input.value = transcript;
  };

  recognition.onend = () => {
    stopVoice();
    // Auto-generate if there's content
    if (input.value.trim().length > 10) {
      setTimeout(() => generateCard(), 500);
    }
  };

  recognition.onerror = (e) => {
    stopVoice();
    if (e.error !== 'no-speech') alert('Erro no reconhecimento de voz: ' + e.error);
  };

  recognition.start();
}

function stopVoice() {
  if (recognition) recognition.stop();
  isRecording = false;
  const btn = document.getElementById('voice-btn');
  if (btn) {
    btn.classList.remove('recording');
    btn.textContent = '🎙️';
    btn.title = 'Clique e fale a demanda';
  }
  const input = document.getElementById('ai-input');
  if (input) input.placeholder = 'Ex: Bug no relatório de inadimplência do Financeiro para o Gabriel, sprint 4...';
}

