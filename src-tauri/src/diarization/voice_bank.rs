use std::collections::HashMap;

#[derive(Debug, Clone)]
pub struct VoiceMatch {
    pub voice_label: String,
    pub is_new: bool,
    pub similarity: f32,
}

pub struct VoiceBank {
    voices: Vec<(String, Vec<Vec<f32>>)>, // (label, embeddings)
    next_id: usize,
    threshold: f32,
    name_map: HashMap<String, String>, // voice_label -> real name
}

impl VoiceBank {
    pub fn new(threshold: f32) -> Self {
        Self {
            voices: Vec::new(),
            next_id: 1,
            threshold,
            name_map: HashMap::new(),
        }
    }

    pub fn match_or_create(&mut self, embedding: &[f32]) -> VoiceMatch {
        let mut best: Option<(usize, f32)> = None;
        for (i, (_, embs)) in self.voices.iter().enumerate() {
            let avg = Self::avg_embedding(embs);
            let sim = Self::cosine_sim(embedding, &avg);
            if sim > self.threshold && best.map(|b| sim > b.1).unwrap_or(true) {
                best = Some((i, sim));
            }
        }

        if let Some((idx, sim)) = best {
            let label = self.voices[idx].0.clone();
            VoiceMatch { voice_label: label, is_new: false, similarity: sim }
        } else {
            let label = format!("Voz {}", self.next_id);
            self.next_id += 1;
            self.voices.push((label.clone(), vec![embedding.to_vec()]));
            VoiceMatch { voice_label: label, is_new: true, similarity: 0.0 }
        }
    }

    /// Update a voice's embedding bank with a new high-quality sample
    pub fn update_embedding(&mut self, voice_label: &str, embedding: &[f32]) {
        if let Some((_, embs)) = self.voices.iter_mut().find(|(l, _)| l == voice_label) {
            embs.push(embedding.to_vec());
        }
    }

    /// Get display name: real name if mapped, otherwise voice label
    pub fn display_name(&self, voice_label: &str) -> String {
        self.name_map.get(voice_label).cloned().unwrap_or_else(|| voice_label.to_string())
    }

    pub fn set_name_map(&mut self, map: HashMap<String, String>) {
        for (voice_label, name) in map {
            self.name_map.insert(voice_label, name);
        }
    }

    pub fn names_locked(&self) -> bool {
        // All voices have names
        self.voices.iter().all(|(label, _)| self.name_map.contains_key(label))
    }

    pub fn voice_count(&self) -> usize {
        self.voices.len()
    }

    /// Get current name map: voice_label -> Option<real_name>
    pub fn speakers(&self) -> Vec<(String, Option<String>)> {
        self.voices.iter()
            .map(|(label, _)| (label.clone(), self.name_map.get(label).cloned()))
            .collect()
    }

    /// Build context string for Claude to identify speakers
    pub fn build_context(&self) -> String {
        let mut ctx = String::from("Vozes detectadas por embedding de voz:\n");
        for (label, embs) in &self.voices {
            ctx.push_str(&format!("- {}: {} amostras de fala\n", label, embs.len()));
        }
        ctx
    }

    fn cosine_sim(a: &[f32], b: &[f32]) -> f32 {
        let (dot, na, nb) = a.iter().zip(b).fold(
            (0.0f32, 0.0f32, 0.0f32),
            |(d, na, nb), (x, y)| (d + x * y, na + x * x, nb + y * y),
        );
        if na == 0.0 || nb == 0.0 { 0.0 } else { dot / (na.sqrt() * nb.sqrt()) }
    }

    fn avg_embedding(embs: &[Vec<f32>]) -> Vec<f32> {
        let n = embs.len() as f32;
        let dim = embs[0].len();
        let mut avg = vec![0.0f32; dim];
        for e in embs {
            for (i, v) in e.iter().enumerate() {
                avg[i] += v / n;
            }
        }
        avg
    }
}
