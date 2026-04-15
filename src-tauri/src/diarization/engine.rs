use pyannote_rs::EmbeddingExtractor;
use std::path::Path;

const SAMPLE_RATE: u32 = 16000;

pub struct DiarizationEngine {
    extractor: EmbeddingExtractor,
}

impl DiarizationEngine {
    pub fn new(models_dir: &Path) -> Result<Self, String> {
        let emb_path = models_dir.join("embedding.bpk");
        if !emb_path.exists() {
            return Err(format!("Modelo embedding não encontrado em {}", models_dir.display()));
        }
        let extractor = EmbeddingExtractor::new(&emb_path)
            .map_err(|e| format!("Erro ao carregar extractor: {e}"))?;
        Ok(Self { extractor })
    }

    /// Extract voice embedding from a PCM i16 segment
    pub fn extract_embedding(&self, samples: &[i16]) -> Option<Vec<f32>> {
        if samples.len() < (SAMPLE_RATE as usize / 2) {
            return None; // skip < 0.5s
        }
        self.extractor.extract(samples, SAMPLE_RATE).ok().map(|e| e.into_inner())
    }
}
