import torch
class QuickGELUActivation(torch.nn.Module):
    def forward(self, x): return x * torch.sigmoid(1.702 * x)
