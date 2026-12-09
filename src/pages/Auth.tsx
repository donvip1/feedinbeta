import { useState, useEffect, useCallback } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useAuth } from '@/hooks/useAuth';
import { SignInForm } from '@/components/auth/SignInForm';
import { SignUpForm } from '@/components/auth/SignUpForm';
import { ForgotPasswordForm } from '@/components/auth/ForgotPasswordForm';
import { Gift, Zap } from 'lucide-react';

const Auth = () => {
  const navigate = useNavigate();
  const [searchParams] = useSearchParams();
  const { user } = useAuth();
  const [showForgotPassword, setShowForgotPassword] = useState(false);
  const [activeTab, setActiveTab] = useState('signin');
  const [prefillEmail, setPrefillEmail] = useState('');

  // Get referrer from sessionStorage (set by /ref/:username page)
  const referrerUsername = sessionStorage.getItem('referrer_username');

  // Callback when signup shows "email already exists" error
  const handleEmailAlreadyExists = useCallback((email: string) => {
    setPrefillEmail(email);
    setActiveTab('signin');
  }, []);

  useEffect(() => {
    // Skip redirect if this is a recovery flow (user clicked password reset link)
    const hash = window.location.hash;
    if (hash.includes('type=recovery')) return;

    if (user) {
      const redirectTo = searchParams.get('redirect') || sessionStorage.getItem('redirectAfterAuth');

      if (redirectTo) {
        sessionStorage.removeItem('redirectAfterAuth');
        navigate(redirectTo);
      } else {
        navigate('/');
      }
    }
  }, [user, navigate, searchParams]);

  const headline =
    showForgotPassword
      ? 'Reset Password'
      : activeTab === 'signup'
        ? 'Create your account'
        : 'Welcome back';
  const subhead =
    showForgotPassword
      ? 'Enter your email to receive a reset link'
      : activeTab === 'signup'
        ? 'Join feedIn and start sharing in minutes.'
        : 'Sign in to pick up right where you left off.';

  return (
    <div className="min-h-screen auth-brand-gradient">
      <div className="mx-auto flex min-h-screen w-full max-w-md flex-col px-6 pb-10 pt-10 sm:pt-14">
        {/* Brand wordmark, as on the mobile app: lightning bolt in a frosted
            rounded square beside the feedIn wordmark */}
        <div className="flex items-center gap-3 animate-fade-in">
          <div className="flex h-14 w-14 items-center justify-center rounded-2xl border border-white/40 bg-white/15">
            <Zap className="h-7 w-7 fill-white text-white" />
          </div>
          <span className="text-[34px] font-black leading-none tracking-tight text-white">
            feedIn
          </span>
        </div>

        {/* Referral Banner */}
        {referrerUsername && (
          <div className="mt-6 flex items-center gap-3 rounded-2xl border border-white/30 bg-white/10 p-3 animate-fade-in">
            <Gift className="h-5 w-5 shrink-0 text-white" />
            <div>
              <p className="text-sm font-semibold text-white">Referred by @{referrerUsername}</p>
              <p className="text-xs text-white/80">Create an account to get started!</p>
            </div>
          </div>
        )}

        {/* Headline */}
        <div className="mt-14 animate-fade-in">
          <h1 className="text-[26px] font-extrabold leading-tight tracking-tight text-white">
            {headline}
          </h1>
          <p className="mt-2 text-[15px] leading-snug text-white/80">{subhead}</p>
        </div>

        {/* Form */}
        <div className="mt-5 animate-fade-in">
          {showForgotPassword ? (
            <div className="rounded-3xl border border-white/25 bg-white/10 p-5 backdrop-blur-sm">
              <ForgotPasswordForm onBack={() => setShowForgotPassword(false)} />
            </div>
          ) : activeTab === 'signin' ? (
            <SignInForm
              onForgotPassword={() => setShowForgotPassword(true)}
              onSwitchToSignUp={() => setActiveTab('signup')}
              prefillEmail={prefillEmail}
            />
          ) : (
            <SignUpForm
              onEmailAlreadyExists={handleEmailAlreadyExists}
              onSwitchToSignIn={() => setActiveTab('signin')}
              referrerUsername={referrerUsername}
            />
          )}
        </div>
      </div>
    </div>
  );
};

export default Auth;
