// Configuração do site. Preencha depois de criar o projeto no Supabase (veja o README.md).
// Enquanto supabaseUrl estiver vazio, o site roda em MODO DEMONSTRAÇÃO (dados fictícios, nada é salvo).
window.CLAN_CONFIG = {
  clanName: "FOR HONOR",
  tagline: "Honra acima de tudo. Unidos na batalha.",

  // Supabase → Project Settings → API → "Project URL"   (ex.: "https://abcdefgh.supabase.co")
  supabaseUrl: "https://oxwuryqvoariuxypviae.supabase.co",

  // Supabase → Project Settings → API Keys → Legacy API Keys → chave "anon" (é pública, pode ficar aqui)
  supabaseAnonKey: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im94d3VyeXF2b2FyaXV4eXB2aWFlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTQ1MDg5NDIsImV4cCI6MjExMDA4NDk0Mn0.0BbpUJBjkX1kJs1okN9zFpiBwXnO3od3g2CldvAQMjM",

  // Opcional: "ID do cliente" do Google (Google Cloud → APIs e serviços → Credenciais; é público).
  // Preenchido, o login usa o botão oficial do Google e a janela mostra o domínio do site
  // em vez do endereço do Supabase. Antes, adicione o domínio do site em
  // "Origens JavaScript autorizadas" desse cliente (veja o README). Vazio = login antigo.
  // Cloudflare Turnstile → "Site Key" (é pública). É o captcha do login por e-mail.
  // A "Secret Key" fica SÓ no Supabase (Authentication → Bot and Abuse Protection). Vazio = sem captcha.
  turnstileSiteKey: "0x4AAAAAAGjuNI9miqZbOfWX",

  googleClientId: "391644068900-tjfotf5828nk8tql4adcbs4g7ai1aeft.apps.googleusercontent.com",
};
